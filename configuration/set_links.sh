#!/bin/bash
# =====================================================================
# set_links.sh
# Membentuk karakteristik dua jalur dengan tc netem:
#   Path A (lewat OVS2) : 5 Mbit/s, delay 1 ms   -> bottleneck
#   Path B (lewat OVS3) : 15 Mbit/s, delay 5 ms  -> jalur alternatif
# Link host ke switch tepi tidak dibatasi.
#
# netem dipasang di port egress switch tepi, sehingga setiap arah
# dibentuk satu kali:
#   OVS1 eth3 (ke OVS2) dan OVS4 eth1 (ke OVS2)  -> Path A
#   OVS1 eth4 (ke OVS3) dan OVS4 eth2 (ke OVS3)  -> Path B
#
# Image gns3/openvswitch tidak memuat perintah tc, jadi tc dijalankan
# dari GNS3 VM di network namespace container lewat nsenter (butuh sudo).
#
# CATATAN: script asli yang dipakai saat 95 run tidak tersimpan. Script ini
# mengikuti versi yang ada di GNS3 VM, dan sudah diuji ulang pada
# 4 Desember 2026. Antrian 50 paket membuat RTT trafik sah sekitar 108 ms
# saat Path A penuh, sama seperti di dataset.
#
# Pemakaian:
#   ./set_links.sh            # pasang netem
#   ./set_links.sh clear      # hapus netem dari semua port
#
# Aman dijalankan ulang (memakai "tc qdisc replace"). Jalankan ulang setiap
# kali node OVS di-restart.
# =====================================================================
set -u

RATE_A="5mbit";  DELAY_A="1ms"
RATE_B="15mbit"; DELAY_B="5ms"
QLIMIT="${QLIMIT:-50}"   # paket

find1() { docker ps --format '{{.Names}}' | grep -E "^GNS3\.$1\." | head -1; }
pid_of() { docker inspect -f '{{.State.Pid}}' "$(find1 "$1")"; }

for n in OVS1 OVS4; do
  if [ -z "$(find1 "$n")" ]; then
    echo "[X] Container $n tidak ditemukan. Start semua node di GNS3."; exit 1
  fi
done

# "<switch> <interface> <rate> <delay> <label>"
LINKS="OVS1 eth3 $RATE_A $DELAY_A A
OVS4 eth1 $RATE_A $DELAY_A A
OVS1 eth4 $RATE_B $DELAY_B B
OVS4 eth2 $RATE_B $DELAY_B B"

fail=0
if [ "${1:-}" = "clear" ]; then
  while read -r sw ifc rate delay label; do
    sudo nsenter -t "$(pid_of "$sw")" -n tc qdisc del dev "$ifc" root 2>/dev/null
  done <<< "$LINKS"
  echo "netem dihapus dari port Path A dan Path B"
  exit 0
fi

echo "Memasang netem (limit $QLIMIT paket)..."
while read -r sw ifc rate delay label; do
  if sudo nsenter -t "$(pid_of "$sw")" -n \
       tc qdisc replace dev "$ifc" root netem rate "$rate" delay "$delay" limit "$QLIMIT"; then
    echo "  Path $label  $sw $ifc : $rate, $delay, limit $QLIMIT"
  else
    echo "  [X] gagal: $sw $ifc"; fail=1
  fi
done <<< "$LINKS"

echo
echo "Ringkasan: Path A = $RATE_A / $DELAY_A (bottleneck), Path B = $RATE_B / $DELAY_B (alternatif)"
exit $fail
