#!/bin/bash
# =====================================================================
# pack_results.sh
# Mengemas seluruh hasil eksperimen jadi satu file .tar.gz yang kecil,
# supaya mudah diunggah untuk dianalisis (tabel + grafik paper).
#
# Pemakaian:
#   ./pack_results.sh            # kemas semua run di ~/sdn_results
#
# Output: ~/sdn_results_<tanggal>.tar.gz
# File besar yang tidak perlu (log mentah hping3) sudah dibatasi oleh
# run_experiment.sh, jadi ukurannya kecil. iperf.json ikut karena berisi
# throughput per detik yang dipakai untuk grafik.
# =====================================================================
set -u

SRC="$HOME/sdn_results"
OUT="$HOME/sdn_results_$(date +%Y%m%d_%H%M).tar.gz"

if [ ! -d "$SRC" ]; then
  echo "GAGAL: $SRC tidak ada."
  exit 1
fi

# Hitung jumlah run yang punya events.csv berisi
n=0
for d in "$SRC"/*/; do
  [ -f "$d/events.csv" ] && [ "$(wc -l < "$d/events.csv" 2>/dev/null)" -gt 1 ] && n=$((n + 1))
done

echo "Mengemas $n run dari $SRC ..."
tar -czf "$OUT" -C "$HOME" \
  --exclude='*.ryu.log' \
  sdn_results

sz=$(du -h "$OUT" | cut -f1)
echo "============================================================"
echo " Selesai: $OUT  ($sz)"
echo " Unggah file ini ke chat untuk dianalisis."
echo "============================================================"
