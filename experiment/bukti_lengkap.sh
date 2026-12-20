#!/bin/bash
# =====================================================================
# bukti_lengkap.sh
# Menjalankan SATU run tambahan dan merekam data yang belum ada di dataset:
#   1. capture paket (.pcap, dibuka di Wireshark)
#   2. penggunaan memori controller dan GNS3 VM
#   3. flow table, meter, dan statistik port OVS dalam bentuk teks
#
# Dijalankan di GNS3 VM setelah semua node di-Start:
#   bash experiment/bukti_lengkap.sh --siapkan     # pasang controller, OVS, netem
#   bash experiment/bukti_lengkap.sh               # run S3A metode usulan (+-4 menit)
#   bash experiment/bukti_lengkap.sh S3C proposed  # skenario / metode lain (opsional)
#
# Hasil: ~/sdn_bukti/bukti_<SKENARIO>_<B|P>/ dan file .tar.gz di ~/sdn_bukti
#
# CATATAN: run ini BUKAN bagian dari 95 run. Perekaman paket menambah beban,
# jadi angkanya tidak untuk dibandingkan dengan dataset utama.
# =====================================================================
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"   # root repo
RUNNER="$HERE/experiment/run_experiment.sh"
CTRL="$HERE/controller/sdn_ddos.py"
PROC="${PROC:-/proc}"
SNAP="${SNAP:-128}"          # byte per paket yang disimpan (header saja)
T_PRE="${T_PRE:-65}"         # detik snapshot sebelum serangan (serangan t=80)
T_ATK="${T_ATK:-82}"         # mulai mencari meter
T_ATK_END="${T_ATK_END:-108}" # batas akhir snapshot saat serangan (selesai t=110)
T_POST="${T_POST:-172}"      # setelah mitigasi dilepas, sebelum controller mati

gagal() { echo "[X] $*" >&2; exit 1; }
find1() { docker ps --format '{{.Names}}' | grep -iE "$1" | head -1; }

[ -f "$RUNNER" ] && [ -f "$CTRL" ] || gagal "Folder experiment/ atau controller/ tidak ada di sebelah script ini."
command -v docker >/dev/null || gagal "docker tidak ada. Script ini harus dijalankan di GNS3 VM, bukan di Windows/Mac."

RYU=$(find1 '\.Ryu\.'); H2=$(find1 '\.(H2|ipterm-2|hping)\.'); H3=$(find1 '\.(H3|ipterm-3)\.')
OVS1=$(find1 '\.OVS1\.'); OVS2=$(find1 '\.OVS2\.'); OVS3=$(find1 '\.OVS3\.'); OVS4=$(find1 '\.OVS4\.')
for p in "Ryu:$RYU" "H2:$H2" "H3:$H3" "OVS1:$OVS1" "OVS2:$OVS2" "OVS3:$OVS3" "OVS4:$OVS4"; do
  [ -n "${p#*:}" ] || gagal "Node ${p%%:*} belum jalan. Start semua node di GNS3 dulu."
done

# --- mode persiapan ---------------------------------------------------
if [ "${1:-}" = "--siapkan" ]; then
  docker exec "$RYU" mkdir -p /root/app
  docker exec -i "$RYU" sh -c 'cat > /root/app/sdn_ddos.py' < "$CTRL" || gagal "Gagal menyalin controller."
  bash "$HERE/configuration/setup_ovs.sh" || gagal "setup_ovs.sh gagal."
  bash "$HERE/configuration/set_links.sh" || gagal "set_links.sh gagal."
  echo; echo "Siap. Lanjutkan dengan: bash experiment/bukti_lengkap.sh"
  exit 0
fi

SCEN="${1:-S3A}"; METHOD="${2:-proposed}"
case "$SCEN" in S1|S2|S3A|S3B|S3C) ;; *) gagal "Skenario harus S1 S2 S3A S3B S3C";; esac
case "$METHOD" in baseline) V=B;; proposed) V=P;; *) gagal "Metode harus baseline atau proposed";; esac
ID="bukti_${SCEN}_${V}"
OUT="$HOME/sdn_bukti/$ID"; RUNDIR="$HOME/sdn_results/$ID"
[ ! -e "$OUT" ] || gagal "$OUT sudah ada. Kalau mau mengulang, jalankan dulu: mv $OUT ${OUT}_lama"

# --- pemeriksaan awal -------------------------------------------------
sudo -n true || gagal "Butuh akses sudo di GNS3 VM."
docker exec "$RYU" cat /root/app/sdn_ddos.py 2>/dev/null | cmp -s - "$CTRL" \
  || gagal "Controller di Ryu belum terpasang atau versinya beda. Jalankan: bash experiment/bukti_lengkap.sh --siapkan"
pid_of() { docker inspect -f '{{.State.Pid}}' "$1"; }
sudo nsenter -t "$(pid_of "$OVS1")" -n tc qdisc show dev eth3 2>/dev/null | grep -q netem \
  || gagal "netem belum terpasang. Jalankan: bash experiment/bukti_lengkap.sh --siapkan"
TCPDUMP=$(command -v tcpdump || ls /usr/sbin/tcpdump /usr/bin/tcpdump 2>/dev/null | head -1)
[ -n "$TCPDUMP" ] || gagal "tcpdump belum ada. Pasang: sudo apt-get update && sudo apt-get install -y tcpdump"
FREE=$(df -Pm "$HOME" | awk 'NR==2{print $4}')
[ "$FREE" -ge 500 ] || gagal "Ruang disk tinggal ${FREE} MB, butuh minimal 500 MB."

mkdir -p "$OUT"/{capture,flowtable} || gagal "Tidak bisa membuat $OUT"

# --- capture: tcpdump milik VM, di network namespace tiap container ----
PIDS=""
capture() {  # nama container filter...
  local nama=$1 pid; pid=$(pid_of "$2"); shift 2
  sudo sh -c 'echo $$ > "$1"; shift; exec "$@"' _ "$OUT/.$nama.pid" \
    nsenter -t "$pid" -n "$TCPDUMP" -i eth0 -n -U -s "$SNAP" -w - "$@" \
    > "$OUT/capture/$nama.pcap" 2> "$OUT/capture/$nama.log" &
  PIDS="$PIDS $!"
}
stop_capture() {
  local f
  for f in "$OUT"/.*.pid; do [ -f "$f" ] && sudo kill -TERM "$(cat "$f")" 2>/dev/null; done
  [ -n "$PIDS" ] && wait $PIDS 2>/dev/null
  sudo rm -f "$OUT"/.*.pid; PIDS=""
}
MEM=""; SNAPPER=""; RUN=""
bersih() { [ -n "$RUN" ] && kill "$RUN" 2>/dev/null; [ -n "$MEM" ] && kill "$MEM" 2>/dev/null
           [ -n "$SNAPPER" ] && kill "$SNAPPER" 2>/dev/null; stop_capture; }
trap 'echo; echo "Dihentikan."; bersih; exit 130' INT TERM

echo "[A] Mulai capture paket"
capture H2_penyerang "$H2"
capture H3_korban "$H3"
capture Ryu_openflow "$RYU" tcp port 6653
sleep 2
for p in $PIDS; do
  kill -0 "$p" 2>/dev/null || { cat "$OUT"/capture/*.log; bersih; rm -rf "$OUT"; gagal "Capture gagal dimulai, lihat pesan di atas."; }
done

# --- run utama, memakai script eksperimen yang sama dengan 95 run ------
echo "[B] Menjalankan $ID, sekitar 4 menit. Jangan ditutup."
MULAI="$OUT/.mulai"; : > "$MULAI"
bash "$RUNNER" "$ID" "$METHOD" "$SCEN" > "$OUT/console.log" 2>&1 &
RUN=$!

# --- memori: RSS ryu-manager + memori terpakai GNS3 VM, tiap 1 detik ---
ryu_pid() {
  local p c
  for p in $(pgrep -f 'sdn_ddos.py'); do
    c=$(cat "$PROC/$p/comm" 2>/dev/null); case "$c" in ryu*|python*) echo "$p"; return;; esac
  done
}
( echo "epoch,ryu_rss_mb,vm_used_mb,vm_total_mb"
  while kill -0 "$RUN" 2>/dev/null; do
    p=$(ryu_pid); rss=""
    [ -n "$p" ] && rss=$(awk '/^VmRSS/{printf "%.1f",$2/1024}' "$PROC/$p/status" 2>/dev/null)
    awk -v e="$(date +%s)" -v r="$rss" '/^MemTotal/{t=$2} /^MemAvailable/{a=$2}
      END{printf "%s,%s,%.1f,%.1f\n",e,r,(t-a)/1024,t/1024}' "$PROC/meminfo"
    sleep 1
  done ) > "$OUT/memory.csv" &
MEM=$!

# --- flow table: sebelum, saat, dan sesudah mitigasi -------------------
of() { docker exec "$1" ovs-ofctl -O OpenFlow13 "$2" br0 2>&1; }
snapshot() {  # nama
  local f="$OUT/flowtable/$1.txt" n c
  { echo "# $ID  fase=$1  t=$(( $(date +%s) - T0 )) s  $(date -Iseconds 2>/dev/null || date)"
    for n in 1 2 3 4; do
      eval "c=\$OVS$n"
      echo; echo "===== OVS$n dump-flows ====="; of "$c" dump-flows
      echo; echo "===== OVS$n dump-ports ====="; of "$c" dump-ports
    done
    echo; echo "===== OVS1 dump-meters ====="; of "$OVS1" dump-meters
    echo; echo "===== OVS1 meter-stats ====="; of "$OVS1" meter-stats
  } > "$f"
  echo "    flow table '$1' tersimpan"
}
tunggu() { while [ $(( $(date +%s) - T0 )) -lt "$1" ]; do kill -0 "$RUN" 2>/dev/null || return 1; sleep 0.5; done; }
( # ping.log dibuat tepat saat pengukuran dimulai (T0)
  while [ ! "$RUNDIR/ping.log" -nt "$MULAI" ]; do kill -0 "$RUN" 2>/dev/null || exit 1; sleep 0.2; done
  T0=$(date +%s)
  tunggu "$T_PRE" && snapshot 1_sebelum_serangan || exit 1
  tunggu "$T_ATK" || exit 1
  while [ $(( $(date +%s) - T0 )) -lt "$T_ATK_END" ]; do
    of "$OVS1" dump-meters | grep -q 'meter=' && break
    sleep 0.5
  done
  snapshot 2_saat_serangan
  tunggu "$T_POST" && snapshot 3_setelah_serangan
) &
SNAPPER=$!

wait "$RUN"; KODE=$?; RUN=""
wait "$MEM" 2>/dev/null; MEM=""
wait "$SNAPPER" 2>/dev/null; SNAPPER=""
stop_capture
trap - INT TERM
rm -f "$MULAI"
[ -d "$RUNDIR" ] && mv "$RUNDIR" "$OUT/run"

# --- pemeriksaan hasil --------------------------------------------------
echo "[C] Memeriksa hasil"
kurang=0
cek() { if eval "$2"; then echo "  [ok]    $1"; else echo "  [GAGAL] $1"; kurang=1; fi; }
paket() { "$TCPDUMP" -nr "$1" 2>/dev/null | wc -l | tr -d ' '; }
{
  cek "run eksperimen selesai (kode $KODE)" '[ "$KODE" = 0 ] && [ -s "$OUT/run/summary.txt" ]'
  for c in H2_penyerang H3_korban Ryu_openflow; do
    n=$(paket "$OUT/capture/$c.pcap"); cek "capture/$c.pcap: $n paket" '[ "$n" -gt 0 ]'
  done
  n=$(awk -F, 'NR>1 && $2!=""' "$OUT/memory.csv" | wc -l | tr -d ' ')
  cek "memory.csv: $n sampel memori controller" '[ "$n" -ge 10 ]'
  for f in 1_sebelum_serangan 2_saat_serangan 3_setelah_serangan; do
    cek "flowtable/$f.txt" 'grep -q "actions=\|goto_table\|meter:" "$OUT/flowtable/$f.txt" 2>/dev/null'
  done
  if [ "$METHOD" = proposed ]; then case "$SCEN" in S3*)
    cek "meter penyerang terekam saat serangan" 'grep -q "meter=" "$OUT/flowtable/2_saat_serangan.txt" 2>/dev/null';;
  esac; fi
  awk -F, 'NR>1 && $2!=""{n++;s+=$2;if($2>m)m=$2} END{if(n)printf "  Memori ryu-manager: rata-rata %.1f MB, maksimum %.1f MB\n",s/n,m}' "$OUT/memory.csv"
} > "$OUT/pemeriksaan.txt"
kurang=$(grep -c GAGAL "$OUT/pemeriksaan.txt")
cat "$OUT/pemeriksaan.txt"
TAR="$HOME/sdn_bukti/$ID.tar.gz"
tar -czf "$TAR" -C "$HOME/sdn_bukti" "$ID" || gagal "Gagal membuat $TAR"
echo "============================================================"
[ "$kurang" = 0 ] && echo " SELESAI, semua data terekam." || echo " ADA $kurang BAGIAN YANG GAGAL, lihat tanda [GAGAL] di atas."
echo " File untuk dikirim: $TAR ($(du -h "$TAR" | cut -f1))"
echo "============================================================"
[ "$kurang" = 0 ]
