#!/bin/bash
# bukti.sh - menunggu mitigasi aktif, lalu menampilkan flow table + meter OVS
# untuk dokumentasi. Jalankan di terminal kedua SETELAH memulai run di
# terminal pertama. Script akan menunggu sendiri sampai meter terpasang,
# jadi tidak perlu menebak timing. Screenshot hasilnya saat sudah muncul.
find1() { docker ps --format '{{.Names}}' | grep -iE "$1" | head -1; }
OVS1=$(find1 '\.OVS1\.')
OVS4=$(find1 '\.OVS4\.')

echo "Menunggu mitigasi aktif (meter terpasang di OVS1)..."
for i in $(seq 1 130); do
  M=$(docker exec "$OVS1" ovs-ofctl -O OpenFlow13 dump-meters br0 2>/dev/null)
  if echo "$M" | grep -q 'meter='; then
    echo "Mitigasi terdeteksi, mengambil flow table."
    break
  fi
  sleep 2
done

echo ""
echo "=================== OVS1 (ingress) FLOW TABLE ==================="
docker exec "$OVS1" ovs-ofctl -O OpenFlow13 dump-flows br0
echo ""
echo "=================== OVS1 METER (pembatas penyerang) ============="
docker exec "$OVS1" ovs-ofctl -O OpenFlow13 dump-meters br0
echo ""
echo "=================== OVS4 (egress) FLOW TABLE ===================="
docker exec "$OVS4" ovs-ofctl -O OpenFlow13 dump-flows br0
