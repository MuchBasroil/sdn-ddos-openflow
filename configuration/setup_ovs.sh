#!/bin/bash
# =====================================================================
# setup_ovs.sh
# Menyiapkan 4 Open vSwitch, IP host, dan IP manajemen controller untuk
# topologi gns3-project/sdn-ddos.gns3. Dijalankan dari GNS3 VM setelah
# semua node di-Start.
#
# CATATAN: script ini disusun ulang setelah eksperimen selesai. Script
# asli yang dipakai saat 95 run tidak tersimpan. Isinya mengikuti
# topologi di controller/sdn_ddos.py (dpid 1-4, nama port, IP host) dan
# file .gns3, dan sudah diuji ulang pada 4 Desember 2026.
#
# Pemakaian:
#   ./setup_ovs.sh                 # IP controller dideteksi dari Ryu eth0
#   CTRL_IP=192.168.100.100 ./setup_ovs.sh
#
# Aman dijalankan ulang (idempotent).
# =====================================================================
set -u

MGMT_NET="192.168.100"
CTRL_PORT=6653
DEFAULT_CTRL_IP="${MGMT_NET}.100"   # dipakai jika Ryu eth0 belum punya IP

find1() { docker ps --format '{{.Names}}' | grep -iE "$1" | head -1; }

RYU=$(find1 '\.Ryu\.')
OVS1=$(find1 '\.OVS1\.'); OVS2=$(find1 '\.OVS2\.')
OVS3=$(find1 '\.OVS3\.'); OVS4=$(find1 '\.OVS4\.')
H1=$(find1 '\.(H1|ipterm-1)\.'); H2=$(find1 '\.(H2|ipterm-2|hping)\.')
H3=$(find1 '\.(H3|ipterm-3)\.'); H4=$(find1 '\.(H4|ipterm-4)\.')

missing=0
for pair in "Ryu:$RYU" "OVS1:$OVS1" "OVS2:$OVS2" "OVS3:$OVS3" "OVS4:$OVS4" \
            "H1:$H1" "H2:$H2" "H3:$H3" "H4:$H4"; do
  name=${pair%%:*}; cid=${pair#*:}
  if [ -z "$cid" ]; then echo "[X] Container $name tidak ditemukan"; missing=1; fi
done
if [ "$missing" = 1 ]; then
  echo "Pastikan semua node sudah di-Start di GNS3, lalu jalankan ulang."
  exit 1
fi

# ---------------------------------------------------------------------
# 1. IP manajemen controller (out-of-band, lewat switch MGMT)
# ---------------------------------------------------------------------
CTRL_IP="${CTRL_IP:-$(docker exec "$RYU" sh -c "ip -4 -o addr show eth0 2>/dev/null" \
          | awk '{print $4}' | cut -d/ -f1 | head -1)}"
if [ -z "$CTRL_IP" ]; then
  CTRL_IP="$DEFAULT_CTRL_IP"
  docker exec "$RYU" ip addr add "$CTRL_IP/24" dev eth0 2>/dev/null
  docker exec "$RYU" ip link set eth0 up
  echo "[i] Ryu eth0 belum punya IP, diberi $CTRL_IP/24"
fi
echo "[i] Controller: tcp:$CTRL_IP:$CTRL_PORT"

# ---------------------------------------------------------------------
# 2. Open vSwitch
#    dpid harus 1-4 karena controller memetakan topologi berdasarkan dpid.
#    eth0 = manajemen (TIDAK masuk br0), eth1.. = data plane.
# ---------------------------------------------------------------------
setup_switch() {
  local cid=$1 n=$2 ports=$3
  local dpid
  dpid=$(printf '%016x' "$n")

  # IP manajemen: OVS1=.11, OVS2=.12, OVS3=.13, OVS4=.14
  docker exec "$cid" sh -c "ovs-vsctl --if-exists del-port br0 eth0"
  docker exec "$cid" sh -c "ip addr flush dev eth0; ip addr add ${MGMT_NET}.1${n}/24 dev eth0; ip link set eth0 up"

  docker exec "$cid" sh -c "
    ovs-vsctl --may-exist add-br br0 &&
    ovs-vsctl set bridge br0 protocols=OpenFlow13 \
      other-config:datapath-id=$dpid fail_mode=secure"

  # port data plane; port lain yang tidak dipakai dikeluarkan dari br0
  local used=" $ports "
  for i in $(seq 1 15); do
    if echo "$used" | grep -q " eth$i "; then
      docker exec "$cid" sh -c "ip link set eth$i up 2>/dev/null; ovs-vsctl --may-exist add-port br0 eth$i"
    else
      docker exec "$cid" sh -c "ovs-vsctl --if-exists del-port br0 eth$i"
    fi
  done

  docker exec "$cid" ovs-vsctl set-controller br0 "tcp:$CTRL_IP:$CTRL_PORT"
  docker exec "$cid" ovs-vsctl set controller br0 connection-mode=out-of-band 2>/dev/null
  docker exec "$cid" ovs-ofctl -O OpenFlow13 del-flows br0 2>/dev/null

  local got
  got=$(docker exec "$cid" ovs-vsctl get bridge br0 other-config:datapath-id | tr -d '"\r')
  echo "OVS$n siap  dpid=$got  port=[$ports ]  mgmt=${MGMT_NET}.1${n}"
}

# OVS1: eth1=H1, eth2=H2, eth3=ke OVS2 (Path A), eth4=ke OVS3 (Path B)
setup_switch "$OVS1" 1 "eth1 eth2 eth3 eth4"
# OVS2 (Path A) dan OVS3 (Path B): eth1=ke OVS1, eth2=ke OVS4
setup_switch "$OVS2" 2 "eth1 eth2"
setup_switch "$OVS3" 3 "eth1 eth2"
# OVS4: eth1=dari OVS2 (Path A), eth2=dari OVS3 (Path B), eth3=H3, eth4=H4
setup_switch "$OVS4" 4 "eth1 eth2 eth3 eth4"

# ---------------------------------------------------------------------
# 3. IP host (satu subnet 10.0.0.0/24, ARP dijawab proxy ARP di controller)
# ---------------------------------------------------------------------
set_host() {
  local cid=$1 ip=$2 name=$3
  docker exec "$cid" sh -c "ip addr flush dev eth0; ip addr add $ip/24 dev eth0; ip link set eth0 up"
  echo "$name siap  $ip/24"
}
set_host "$H1" 10.0.0.1 H1
set_host "$H2" 10.0.0.2 H2
set_host "$H3" 10.0.0.3 H3
set_host "$H4" 10.0.0.4 H4

echo
echo "Selesai. Lanjutkan dengan ./configuration/set_links.sh"
echo "Cek koneksi controller: docker exec $OVS1 ovs-vsctl show  (cari is_connected: true)"
