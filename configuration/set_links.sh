#!/bin/bash
# =====================================================================
# set_links.sh
# Membentuk karakteristik dua jalur dengan tc netem di setiap ujung link:
#   Path A (lewat OVS2) : 5 Mbit/s, delay 1 ms   -> bottleneck
#   Path B (lewat OVS3) : 15 Mbit/s, delay 5 ms  -> jalur alternatif
# Link host ke switch tepi tidak dibatasi.
#
# CATATAN: script ini disusun ulang setelah eksperimen selesai. Script
# asli tidak tersimpan. Kapasitas dan delay sesuai paper; panjang antrian
# (QLIMIT) tidak tercatat, jadi dibuat sebagai variabel. Belum diuji ulang.
#
# Pemakaian:
#   ./set_links.sh            # pasang netem
#   ./set_links.sh clear      # hapus netem dari semua port
#
# Aman dijalankan ulang (memakai "tc qdisc replace").
# =====================================================================
set -u

RATE_A="5mbit";  DELAY_A="1ms"
RATE_B="15mbit"; DELAY_B="5ms"
QLIMIT="${QLIMIT:-1000}"   # paket; sesuaikan bila nilai aslinya diketahui

find1() { docker ps --format '{{.Names}}' | grep -iE "$1" | head -1; }
OVS1=$(find1 '\.OVS1\.'); OVS2=$(find1 '\.OVS2\.')
OVS3=$(find1 '\.OVS3\.'); OVS4=$(find1 '\.OVS4\.')

for pair in "OVS1:$OVS1" "OVS2:$OVS2" "OVS3:$OVS3" "OVS4:$OVS4"; do
  if [ -z "${pair#*:}" ]; then
    echo "[X] Container ${pair%%:*} tidak ditemukan. Start semua node di GNS3."; exit 1
  fi
done

# daftar port per jalur: "<container> <interface>"
PATH_A="$OVS1 eth3
$OVS2 eth1
$OVS2 eth2
$OVS4 eth1"
PATH_B="$OVS1 eth4
$OVS3 eth1
$OVS3 eth2
$OVS4 eth2"

apply() {
  local list=$1 rate=$2 delay=$3 label=$4
  echo "$list" | while read -r cid ifc; do
    docker exec "$cid" tc qdisc replace dev "$ifc" root netem \
      rate "$rate" delay "$delay" limit "$QLIMIT" \
      && echo "  $label  $(docker exec "$cid" hostname 2>/dev/null | tr -d '\r') $ifc : $rate, $delay"
  done
}

clear_all() {
  printf '%s\n%s\n' "$PATH_A" "$PATH_B" | while read -r cid ifc; do
    docker exec "$cid" tc qdisc del dev "$ifc" root 2>/dev/null
  done
  echo "netem dihapus dari semua port Path A dan Path B"
}

if [ "${1:-}" = "clear" ]; then clear_all; exit 0; fi

echo "Memasang netem (limit $QLIMIT paket)..."
apply "$PATH_A" "$RATE_A" "$DELAY_A" "Path A"
apply "$PATH_B" "$RATE_B" "$DELAY_B" "Path B"
echo
echo "Ringkasan: Path A = $RATE_A / $DELAY_A (bottleneck), Path B = $RATE_B / $DELAY_B (alternatif)"
echo "Cek: docker exec $OVS1 tc qdisc show dev eth3"
