#!/bin/bash
# =====================================================================
# run_all.sh
# Menjalankan SELURUH matriks eksperimen SDN DDoS secara berurutan.
# Memanggil run_experiment.sh satu per satu. Bisa ditinggal semalaman.
#
# Matriks (SEEDS pengulangan tiap kondisi):
#   S1, S2        : baseline, proposed                      -> 2 varian
#   S3A, S3B, S3C : baseline, proposed, +3 ablation usulan  -> 5 varian
#
#   Default SEEDS=5  ->  (2*2 + 3*5) * 5 = 95 run
#   Tiap run ~3,5 menit, jadi total kira-kira 5,5 jam.
#
# Penamaan run_id: <SKENARIO>_<VARIAN>_r<seed>
#   B  = baseline        P  = proposed (usulan penuh)
#   NS = proposed tanpa Tahap 2   (NO_STAGE2)
#   FP = proposed polling tetap   (FIXED_POLL)
#   NR = proposed tanpa reroute   (NO_REROUTE)
#
# AMAN DIULANG: run yang sudah punya events.csv berisi akan DILEWATI,
# jadi kalau mati di tengah jalan tinggal jalankan ulang perintah ini.
#
# Pemakaian:
#   ./run_all.sh            # jalankan semua (SEEDS=5)
#   SEEDS=3 ./run_all.sh    # versi lebih cepat untuk uji coba
#   ./run_all.sh --list     # hanya tampilkan daftar run tanpa menjalankan
# =====================================================================
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
RUNNER="$HERE/run_experiment.sh"
SEEDS="${SEEDS:-5}"
RESDIR="$HOME/sdn_results"
MASTER="$RESDIR/run_all.log"
mkdir -p "$RESDIR"

if [ ! -x "$RUNNER" ]; then
  echo "GAGAL: $RUNNER tidak ada atau belum executable (chmod +x run_experiment.sh)."
  exit 1
fi

# ---------------------------------------------------------------------
# Susun daftar job. Urutan: seed terluar, supaya kalau berhenti di
# tengah, seed 1..k sudah lengkap untuk SEMUA kondisi (bukan separuh).
# ---------------------------------------------------------------------
JOBS=()
add() { JOBS+=("$1|$2|$3|$4"); }   # run_id | method | scenario | extra_env

for r in $(seq 1 "$SEEDS"); do
  for s in S1 S2; do
    add "${s}_B_r${r}"  baseline "$s" ""
    add "${s}_P_r${r}"  proposed "$s" ""
  done
  for s in S3A S3B S3C; do
    add "${s}_B_r${r}"   baseline "$s" ""
    add "${s}_P_r${r}"   proposed "$s" ""
    add "${s}_NS_r${r}"  proposed "$s" "NO_STAGE2=1"
    add "${s}_FP_r${r}"  proposed "$s" "FIXED_POLL=1"
    add "${s}_NR_r${r}"  proposed "$s" "NO_REROUTE=1"
  done
done

TOTAL=${#JOBS[@]}

if [ "${1:-}" = "--list" ]; then
  i=0
  for j in "${JOBS[@]}"; do
    i=$((i + 1))
    IFS='|' read -r id m s e <<< "$j"
    printf "%3d. %-12s %-9s %-4s %s\n" "$i" "$id" "$m" "$s" "$e"
  done
  echo "Total: $TOTAL run"
  exit 0
fi

# ---------------------------------------------------------------------
# run yang dianggap sudah selesai: events.csv ada dan lebih dari 1 baris
# ---------------------------------------------------------------------
is_done() {
  local d="$RESDIR/$1/events.csv"
  [ -f "$d" ] && [ "$(wc -l < "$d" 2>/dev/null)" -gt 1 ]
}

PER_RUN_MIN=4           # perkiraan menit per run untuk ETA
echo "============================================================" | tee -a "$MASTER"
echo " MULAI matriks: $TOTAL run, SEEDS=$SEEDS" | tee -a "$MASTER"
echo " Perkiraan durasi: ~$((TOTAL * PER_RUN_MIN / 60)) jam $((TOTAL * PER_RUN_MIN % 60)) menit" | tee -a "$MASTER"
echo " Waktu mulai: $(date -Iseconds)" | tee -a "$MASTER"
echo "============================================================" | tee -a "$MASTER"

i=0
done_cnt=0
fail=()
start_epoch=$(date +%s)

for j in "${JOBS[@]}"; do
  i=$((i + 1))
  IFS='|' read -r id m s e <<< "$j"

  if is_done "$id"; then
    echo "[$i/$TOTAL] LEWATI (sudah ada): $id" | tee -a "$MASTER"
    done_cnt=$((done_cnt + 1))
    continue
  fi

  left=$((TOTAL - i))
  echo "" | tee -a "$MASTER"
  echo ">>> [$i/$TOTAL] $(date +%H:%M:%S)  $id  ($m $s $e)  sisa ~$((left * PER_RUN_MIN)) menit" | tee -a "$MASTER"

  "$RUNNER" "$id" "$m" "$s" "$e" >> "$MASTER" 2>&1

  # Verifikasi hasil; kalau gagal (OVS tidak connect dll) coba sekali lagi
  if ! is_done "$id"; then
    echo "    HASIL KOSONG, mencoba ulang sekali..." | tee -a "$MASTER"
    sleep 5
    "$RUNNER" "$id" "$m" "$s" "$e" >> "$MASTER" 2>&1
  fi

  if is_done "$id"; then
    done_cnt=$((done_cnt + 1))
    # cuplik baris ringkasan penting ke layar
    grep -E 'alarm|mitigate|reroute|release|attack  ' "$RESDIR/$id/summary.txt" 2>/dev/null \
      | sed 's/^/    /'
  else
    echo "    !!! GAGAL: $id (cek $MASTER)" | tee -a "$MASTER"
    fail+=("$id")
  fi

  sleep 3   # jeda antar run agar OVS sempat lepas dari controller lama
done

el=$(( $(date +%s) - start_epoch ))
echo "" | tee -a "$MASTER"
echo "============================================================" | tee -a "$MASTER"
echo " SELESAI. Berhasil: $done_cnt/$TOTAL   Durasi: $((el / 3600))j $(((el % 3600) / 60))m" | tee -a "$MASTER"
if [ "${#fail[@]}" -gt 0 ]; then
  echo " GAGAL (${#fail[@]}): ${fail[*]}" | tee -a "$MASTER"
  echo " Jalankan ./run_all.sh lagi untuk mengulang yang gagal saja." | tee -a "$MASTER"
fi
echo " Semua hasil ada di: $RESDIR/<run_id>/" | tee -a "$MASTER"
echo "============================================================" | tee -a "$MASTER"
