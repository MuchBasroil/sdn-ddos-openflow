#!/bin/bash
# =====================================================================
# run_experiment.sh
# Menjalankan SATU run eksperimen SDN DDoS secara otomatis dari GNS3 VM.
#
# Semua dikendalikan via docker exec sehingga tidak perlu klik konsol
# atau pakai stopwatch. Nama container GNS3 dideteksi otomatis.
#
# Pemakaian:
#   ./run_experiment.sh <RUN_ID> <METHOD> <SCENARIO> [EXTRA_ENV]
#
#   METHOD   : baseline | proposed
#   SCENARIO : S1  = normal, tanpa serangan
#              S2  = flash crowd (beban sah tinggi dari H2, iperf3)
#              S3A = SYN flood 1 flow        (hping3 -S -p 80)
#              S3B = UDP flood               (hping3 -2 -p 53)
#              S3C = SYN flood port acak     (hping3 -S -p ++1)
#   EXTRA_ENV: opsional, untuk ablation metode usulan, contoh:
#              "NO_STAGE2=1" | "FIXED_POLL=1" | "NO_REROUTE=1"
#
# Contoh:
#   ./run_experiment.sh uji_auto proposed S3A
#   ./run_experiment.sh S3C_P_r1 proposed S3C
#   ./run_experiment.sh S3A_B_r1 baseline S3A
#   ./run_experiment.sh S3A_NS_r1 proposed S3A "NO_STAGE2=1"
#
# Hasil ditaruh di:  ~/sdn_results/<RUN_ID>/
#   events.csv, stats.csv  -> dari controller
#   iperf.json             -> throughput H1 -> korban
#   ping.log               -> latency / loss H1 -> korban (dengan timestamp)
#   cpu_host.csv           -> CPU proses ryu-manager (sampel 1 s dari GNS3 VM)
#   attack.log / flash.log -> statistik akhir hping3 / iperf3 H2
#   ryu.log                -> log mentah controller
#   meta.txt               -> metadata run (waktu mulai serangan, dll)
#   summary.txt            -> ringkasan otomatis per fase
# =====================================================================
set -u

RUN_ID="${1:-}"
METHOD="${2:-}"
SCENARIO="${3:-}"
EXTRA_ENV="${4:-}"

usage() {
  sed -n '2,35p' "$0"
  exit 1
}
[ -z "$RUN_ID" ] && usage
[ -z "$METHOD" ] && usage
[ -z "$SCENARIO" ] && usage
case "$METHOD" in baseline|proposed) ;; *) echo "METHOD harus baseline|proposed"; exit 1;; esac
case "$SCENARIO" in S1|S2|S3A|S3B|S3C) ;; *) echo "SCENARIO harus S1 S2 S3A S3B S3C"; exit 1;; esac

# ---------------------------------------------------------------------
# Jadwal (detik)
# ---------------------------------------------------------------------
TOTAL=180            # total durasi pengukuran iperf/ping
ATTACK_START=80      # serangan mulai pada t=80 (controller warmup 60 s sudah lewat)
ATTACK_DUR=30        # serangan berjalan 30 s
WAIT_CONNECT=40      # batas tunggu 4 OVS tersambung ke controller baru

# ---------------------------------------------------------------------
# Alamat host
# ---------------------------------------------------------------------
CLIENT=10.0.0.1      # H1, client normal (pengukuran dijalankan di sini)
ATTACKER=10.0.0.2    # H2, penyerang / sumber flash crowd
VICTIM=10.0.0.3      # H3, server korban
PORT_MAIN=5201       # iperf3 server untuk H1
PORT_FLASH=5202      # iperf3 server untuk flash crowd H2 (S2)

# ---------------------------------------------------------------------
# Deteksi nama container GNS3 otomatis
# ---------------------------------------------------------------------
find1() { docker ps --format '{{.Names}}' | grep -iE "$1" | head -1; }

RYU=$(find1 '\.Ryu\.')
H1=$(find1 '\.(H1|ipterm-1)\.')
H2=$(find1 '\.(H2|ipterm-2|hping)\.')
H3=$(find1 '\.(H3|ipterm-3)\.')

miss=0
for pair in "RYU:$RYU" "H1:$H1" "H2:$H2" "H3:$H3"; do
  name="${pair%%:*}"; val="${pair#*:}"
  if [ -z "$val" ]; then echo "GAGAL: container $name tidak ditemukan"; miss=1; fi
done
if [ "$miss" = "1" ]; then
  echo "--- daftar container yang sedang jalan ---"
  docker ps --format '{{.Names}}'
  echo "Pastikan semua node (Ryu, H1/H2/H3) sudah di-Start di GNS3."
  exit 1
fi

echo "============================================================"
echo " RUN_ID   : $RUN_ID"
echo " METHOD   : $METHOD   SCENARIO: $SCENARIO   EXTRA: ${EXTRA_ENV:-(none)}"
echo " Ryu      : $RYU"
echo " H1(cli)  : $H1"
echo " H2(atk)  : $H2"
echo " H3(vic)  : $H3"
echo "============================================================"

RESULTS="$HOME/sdn_results/$RUN_ID"
rm -rf "$RESULTS"
mkdir -p "$RESULTS"

# ---------------------------------------------------------------------
# 1. Bersihkan sisa proses lama, siapkan folder log di container Ryu
# ---------------------------------------------------------------------
echo "[1] Menyiapkan controller..."
docker exec "$RYU" pkill -f sdn_ddos.py 2>/dev/null
docker exec "$RYU" pkill -f fwd_base.py 2>/dev/null
docker exec "$RYU" pkill -f ryu-manager 2>/dev/null
docker exec "$H1" pkill iperf3 2>/dev/null
docker exec "$H1" pkill ping 2>/dev/null
docker exec "$H2" pkill hping3 2>/dev/null
docker exec "$H2" pkill iperf3 2>/dev/null
sleep 2
docker exec "$RYU" sh -c "mkdir -p /root/app/logs && rm -rf /root/app/logs/$RUN_ID /root/app/logs/$RUN_ID.ryu.log"

# Matikan iperf3 server lama di korban, nyalakan dua server (main + flash)
docker exec "$H3" pkill iperf3 2>/dev/null
sleep 1
docker exec -d "$H3" iperf3 -s -p "$PORT_MAIN"
docker exec -d "$H3" iperf3 -s -p "$PORT_FLASH"

# ---------------------------------------------------------------------
# 2. Jalankan controller di latar belakang
# ---------------------------------------------------------------------
echo "[2] Menjalankan ryu-manager ($METHOD)..."
docker exec -d "$RYU" sh -c \
  "cd /root/app && METHOD=$METHOD RUN_ID=$RUN_ID LOG_DIR=/root/app/logs $EXTRA_ENV \
   ryu-manager --ofp-tcp-listen-port 6653 /root/app/sdn_ddos.py \
   > /root/app/logs/$RUN_ID.ryu.log 2>&1"

# Tunggu sampai 4 OVS tersambung (controller mencetak 'tersambung' per switch)
echo -n "[3] Menunggu 4 OVS tersambung"
connected=0
for i in $(seq 1 "$WAIT_CONNECT"); do
  sleep 1
  connected=$(docker exec "$RYU" sh -c "grep -c tersambung /root/app/logs/$RUN_ID.ryu.log 2>/dev/null" | tr -d '\r')
  connected=${connected:-0}
  echo -n " .$connected"
  [ "$connected" -ge 4 ] && break
done
echo ""
if [ "${connected:-0}" -lt 4 ]; then
  echo "PERINGATAN: baru $connected/4 OVS tersambung. Lanjut tetap, tapi cek ryu.log."
fi
sleep 3   # beri waktu flow rute awal terpasang

# ---------------------------------------------------------------------
# 3. Temukan PID ryu-manager di GNS3 VM untuk sampling CPU
#    (lewati wrapper 'sh -c' yang command line-nya juga memuat sdn_ddos.py)
# ---------------------------------------------------------------------
RYU_PID=""
for p in $(pgrep -f 'sdn_ddos.py'); do
  c=$(cat "/proc/$p/comm" 2>/dev/null)
  case "$c" in sh|bash|dash|"") ;; *) RYU_PID=$p ;; esac
done
echo "[4] PID ryu-manager: ${RYU_PID:-(tidak ketemu, CPU host dilewati)} ($(cat /proc/${RYU_PID:-0}/comm 2>/dev/null))"

read_cpu() {   # argumen: pid -> cetak (utime+stime) dalam tick
  local s rest
  s=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
  rest=${s#*) }
  echo "$rest" | awk '{print $12+$13}'
}

cpu_sampler() {
  local pid="$1" out="$2" tck prev now pct
  tck=$(getconf CLK_TCK)
  echo "epoch,cpu_pct" > "$out"
  prev=$(read_cpu "$pid") || return
  # Pakai cek /proc, bukan kill -0: proses milik root, script jalan sebagai gns3
  while [ -d "/proc/$pid" ]; do
    sleep 1
    now=$(read_cpu "$pid") || break
    pct=$(awk "BEGIN{d=$now-$prev; if(d<0)d=0; printf \"%.1f\", 100*d/$tck}")
    echo "$(date +%s.%N),$pct" >> "$out"
    prev=$now
  done
}

if [ -n "$RYU_PID" ]; then
  cpu_sampler "$RYU_PID" "$RESULTS/cpu_host.csv" &
  CPU_PID=$!
else
  CPU_PID=""
fi

# ---------------------------------------------------------------------
# 4. Mulai pengukuran di H1 (throughput + latency) ke korban
# ---------------------------------------------------------------------
T0=$(date +%s)
echo "[5] T0=$T0  mulai iperf3 + ping (H1 -> korban), durasi ${TOTAL}s"
docker exec "$H1" iperf3 -c "$VICTIM" -p "$PORT_MAIN" -t "$TOTAL" -i 1 -J \
  > "$RESULTS/iperf.json" 2>&1 &
IPERF_PID=$!
docker exec "$H1" ping -D -i 0.5 -w "$TOTAL" "$VICTIM" \
  > "$RESULTS/ping.log" 2>&1 &
PING_PID=$!

# ---------------------------------------------------------------------
# 5. Tunggu sampai jadwal serangan, lalu lancarkan serangan dari H2
#    hping3 dihentikan dengan SIGINT agar mencetak statistik akhirnya
# ---------------------------------------------------------------------
sleep "$ATTACK_START"
ATTACK_EPOCH=$(date +%s.%N)
echo "[6] t=${ATTACK_START}s (epoch ${ATTACK_EPOCH%.*})  serangan: $SCENARIO"

HP="timeout -s INT $ATTACK_DUR hping3"
case "$SCENARIO" in
  S1)
    echo "    (S1 normal, tidak ada serangan)"
    ;;
  S2)
    # flash crowd: beban SAH tinggi dari H2, bukan flood
    docker exec "$H2" iperf3 -c "$VICTIM" -p "$PORT_FLASH" -t "$ATTACK_DUR" \
      > "$RESULTS/flash.log" 2>&1 &
    ;;
  S3A)
    ( docker exec "$H2" sh -c "$HP -S -p 80 -i u1000 $VICTIM 2>&1" | tail -n 5 \
      > "$RESULTS/attack.log" ) &
    ;;
  S3B)
    ( docker exec "$H2" sh -c "$HP -2 -p 53 -i u1000 $VICTIM 2>&1" | tail -n 5 \
      > "$RESULTS/attack.log" ) &
    ;;
  S3C)
    ( docker exec "$H2" sh -c "$HP -S -p ++1 -i u1000 $VICTIM 2>&1" | tail -n 5 \
      > "$RESULTS/attack.log" ) &
    ;;
esac

# ---------------------------------------------------------------------
# 6. Tunggu pengukuran selesai, lalu beres-beres
# ---------------------------------------------------------------------
echo "[7] Menunggu iperf3 selesai..."
wait "$IPERF_PID" 2>/dev/null
wait "$PING_PID" 2>/dev/null

echo "[8] Menghentikan controller dan server..."
docker exec "$RYU" pkill -f sdn_ddos.py 2>/dev/null
docker exec "$H3" pkill iperf3 2>/dev/null
docker exec "$H2" pkill hping3 2>/dev/null
sleep 2
[ -n "$CPU_PID" ] && kill "$CPU_PID" 2>/dev/null

# ---------------------------------------------------------------------
# 7. Tarik log controller keluar (pakai cat, bukan docker cp,
#    karena /root/app ter-mount persistent-dir GNS3)
# ---------------------------------------------------------------------
echo "[9] Mengumpulkan hasil ke $RESULTS"
for f in events.csv stats.csv; do
  docker exec "$RYU" sh -c "cat /root/app/logs/$RUN_ID/$f 2>/dev/null" > "$RESULTS/$f"
done
docker exec "$RYU" sh -c "cat /root/app/logs/$RUN_ID.ryu.log 2>/dev/null" > "$RESULTS/ryu.log"

# ---------------------------------------------------------------------
# 8. Metadata
# ---------------------------------------------------------------------
{
  echo "run_id=$RUN_ID"
  echo "method=$METHOD"
  echo "scenario=$SCENARIO"
  echo "extra_env=${EXTRA_ENV:-}"
  echo "total_s=$TOTAL"
  echo "attack_start_s=$ATTACK_START"
  echo "attack_dur_s=$ATTACK_DUR"
  echo "t0_epoch=$T0"
  echo "attack_epoch=$ATTACK_EPOCH"
  echo "client=$CLIENT attacker=$ATTACKER victim=$VICTIM"
  echo "ryu_container=$RYU"
  echo "ryu_pid=${RYU_PID:-}"
  echo "finished=$(date -Iseconds)"
} > "$RESULTS/meta.txt"

# ---------------------------------------------------------------------
# 9. Ringkasan otomatis per fase (python3 ada di GNS3 VM)
#    pre    = 10..80 s, attack = 80..110 s, post = 110..180 s (relatif T0)
# ---------------------------------------------------------------------
python3 - "$RESULTS" "$T0" "$ATTACK_EPOCH" "$ATTACK_DUR" > "$RESULTS/summary.txt" <<'PY'
import csv, json, os, re, sys
d, t0, atk, dur = sys.argv[1], float(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
a_rel = atk - t0
phases = [('pre', 10, a_rel), ('attack', a_rel, a_rel + dur), ('post', a_rel + dur, 180)]

def mean(x):
    return sum(x) / len(x) if x else float('nan')

# event controller
ev = {}
try:
    for r in csv.DictReader(open(os.path.join(d, 'events.csv'))):
        if r['event'] not in ev:
            ev[r['event']] = float(r['epoch'])
except Exception:
    pass
print('== Event (detik setelah serangan mulai) ==')
for k in ('alarm', 'confirm', 'mitigate', 'reroute', 'release', 'benign_shift'):
    print('  %-13s %s' % (k, '%.2f' % (ev[k] - atk) if k in ev else '-'))
alarms = sum(1 for r in csv.DictReader(open(os.path.join(d, 'events.csv')))
             if r['event'] in ('alarm', 'mitigate') and float(r['epoch']) < atk) \
    if os.path.exists(os.path.join(d, 'events.csv')) else 0
print('  false alarm sebelum serangan: %d' % alarms)

# throughput iperf3
print('== Throughput H1 -> korban (Mbit/s) ==')
try:
    j = json.load(open(os.path.join(d, 'iperf.json')))
    iv = [(i['sum']['start'], i['sum']['bits_per_second'] / 1e6) for i in j['intervals']]
    for name, a, b in phases:
        print('  %-7s %.2f' % (name, mean([v for s, v in iv if a <= s < b])))
except Exception as e:
    print('  gagal baca iperf.json: %s' % e)

# RTT dan loss ping
print('== RTT H1 -> korban (ms) dan reply ==')
try:
    pts = []
    for line in open(os.path.join(d, 'ping.log')):
        m = re.match(r'\[(\d+\.\d+)\].*time=([\d.]+)', line)
        if m:
            pts.append((float(m.group(1)) - t0, float(m.group(2))))
    for name, a, b in phases:
        v = [r for s, r in pts if a <= s < b]
        exp = int((b - a) / 0.5)
        print('  %-7s rtt=%.1f  reply=%d/%d' % (name, mean(v), len(v), exp))
except Exception as e:
    print('  gagal baca ping.log: %s' % e)

# CPU controller
try:
    rows = list(csv.DictReader(open(os.path.join(d, 'cpu_host.csv'))))
    c = [(float(r['epoch']) - t0, float(r['cpu_pct'])) for r in rows]
    print('== CPU ryu-manager (%%), %d sampel ==' % len(c))
    for name, a, b in phases:
        print('  %-7s %.1f' % (name, mean([v for s, v in c if a <= s < b])))
except Exception as e:
    print('== CPU: gagal (%s) ==' % e)

# jumlah stats request
try:
    rows = list(csv.DictReader(open(os.path.join(d, 'stats.csv'))))
    print('== Stats request total: %s ==' % rows[-1]['stats_requests'])
except Exception:
    pass
PY

echo "============================================================"
echo " SELESAI. Isi $RESULTS :"
ls -la "$RESULTS"
echo "------------------------------------------------------------"
cat "$RESULTS/summary.txt"
echo "------------------------------------------------------------"
echo " Statistik serangan (hping3/iperf3 H2):"
cat "$RESULTS/attack.log" "$RESULTS/flash.log" 2>/dev/null
echo "============================================================"
