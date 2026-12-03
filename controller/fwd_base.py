# -*- coding: utf-8 -*-
"""
fwd_base.py
Forwarding dasar untuk topologi sdn-ddos (4 Open vSwitch, 2 jalur).

- Jalur dipasang secara proaktif berdasarkan IP tujuan.
- ARP ditangani oleh controller (tanpa flooding), sehingga loop
  OVS1-OVS2-OVS4-OVS3 tidak menimbulkan broadcast storm.
- Port dikenali dari NAMA interface (eth1, eth2, ...), bukan nomor
  port OpenFlow, karena keduanya bisa berbeda di Open vSwitch.

Jalankan di node Ryu:
    ryu-manager --ofp-tcp-listen-port 6653 /root/app/fwd_base.py
"""
from ryu.base import app_manager
from ryu.controller import ofp_event
from ryu.controller.handler import CONFIG_DISPATCHER, MAIN_DISPATCHER, set_ev_cls
from ryu.ofproto import ofproto_v1_3
from ryu.lib.packet import packet, ethernet, arp, ether_types

# IP host -> (dpid switch tepi, nama port tempat host tersambung)
HOSTS = {
    '10.0.0.1': (1, 'eth1'),   # H1, client normal
    '10.0.0.2': (1, 'eth2'),   # H2, penyerang
    '10.0.0.3': (4, 'eth3'),   # H3, server korban
    '10.0.0.4': (4, 'eth4'),   # H4, server kedua
}
LEFT = ('10.0.0.1', '10.0.0.2')    # host di sisi OVS1
RIGHT = ('10.0.0.3', '10.0.0.4')   # host di sisi OVS4

# Port uplink di switch tepi untuk setiap jalur
EDGE_UPLINK = {
    'A': {1: 'eth3', 4: 'eth1'},   # Path A lewat OVS2 (bottleneck)
    'B': {1: 'eth4', 4: 'eth2'},   # Path B lewat OVS3 (alternatif)
}
# Switch transit: eth1 menghadap OVS1, eth2 menghadap OVS4
TRANSIT = {
    2: {'left': 'eth1', 'right': 'eth2'},
    3: {'left': 'eth1', 'right': 'eth2'},
}

PRIO_ROUTE = 10
PRIO_ARP = 20


class FwdBase(app_manager.RyuApp):
    OFP_VERSIONS = [ofproto_v1_3.OFP_VERSION]

    def __init__(self, *args, **kwargs):
        super(FwdBase, self).__init__(*args, **kwargs)
        self.datapaths = {}   # dpid -> objek datapath
        self.port_no = {}     # dpid -> {nama port: nomor port OpenFlow}
        self.arp_table = {}   # ip -> mac
        # jalur yang dipakai untuk menuju setiap host (awal: Path A)
        self.path_to = dict((ip, 'A') for ip in HOSTS)

    # ------------------------------------------------------------------
    # Utilitas
    # ------------------------------------------------------------------
    def add_flow(self, dp, priority, match, actions, idle=0, hard=0):
        ofp, parser = dp.ofproto, dp.ofproto_parser
        inst = [parser.OFPInstructionActions(ofp.OFPIT_APPLY_ACTIONS, actions)]
        dp.send_msg(parser.OFPFlowMod(
            datapath=dp, priority=priority, match=match, instructions=inst,
            idle_timeout=idle, hard_timeout=hard))

    def send_packet(self, dpid, port_name, data):
        """Kirim paket mentah keluar dari port tertentu di switch dpid."""
        dp = self.datapaths.get(dpid)
        ports = self.port_no.get(dpid, {})
        if dp is None or port_name not in ports:
            return
        ofp, parser = dp.ofproto, dp.ofproto_parser
        actions = [parser.OFPActionOutput(ports[port_name])]
        dp.send_msg(parser.OFPPacketOut(
            datapath=dp, buffer_id=ofp.OFP_NO_BUFFER,
            in_port=ofp.OFPP_CONTROLLER, actions=actions, data=data))

    def out_port_name(self, dpid, dst_ip):
        """Nama port keluar di switch dpid untuk paket menuju dst_ip."""
        host_dpid, host_port = HOSTS[dst_ip]
        if dpid == host_dpid:
            return host_port
        if dpid in (1, 4):
            return EDGE_UPLINK[self.path_to[dst_ip]][dpid]
        side = 'right' if dst_ip in RIGHT else 'left'
        return TRANSIT[dpid][side]

    def install_routes(self, dp):
        """Pasang flow rule jalur untuk semua host di satu switch."""
        parser, ofp = dp.ofproto_parser, dp.ofproto
        dpid = dp.id
        for ip in sorted(HOSTS):
            name = self.out_port_name(dpid, ip)
            port = self.port_no.get(dpid, {}).get(name)
            if port is None:
                self.logger.warning('OVS%s: port %s tidak ditemukan', dpid, name)
                continue
            match = parser.OFPMatch(eth_type=ether_types.ETH_TYPE_IP, ipv4_dst=ip)
            self.add_flow(dp, PRIO_ROUTE, match, [parser.OFPActionOutput(port)])
            self.logger.info('OVS%s: menuju %s keluar lewat %s', dpid, ip, name)
        # Switch tepi meneruskan semua ARP ke controller
        if dpid in (1, 4):
            match = parser.OFPMatch(eth_type=ether_types.ETH_TYPE_ARP)
            actions = [parser.OFPActionOutput(ofp.OFPP_CONTROLLER,
                                              ofp.OFPCML_NO_BUFFER)]
            self.add_flow(dp, PRIO_ARP, match, actions)

    def set_path(self, dst_ip, path):
        """Pindahkan jalur menuju dst_ip ke Path 'A' atau 'B'.
        Fungsi ini nanti dipakai oleh modul mitigasi."""
        self.path_to[dst_ip] = path
        for dpid in (1, 4):
            dp = self.datapaths.get(dpid)
            if dp is not None and dpid in self.port_no:
                self.install_routes(dp)
        self.logger.info('Jalur menuju %s dipindah ke Path %s', dst_ip, path)

    # ------------------------------------------------------------------
    # Event OpenFlow
    # ------------------------------------------------------------------
    @set_ev_cls(ofp_event.EventOFPSwitchFeatures, CONFIG_DISPATCHER)
    def on_features(self, ev):
        dp = ev.msg.datapath
        ofp, parser = dp.ofproto, dp.ofproto_parser
        self.datapaths[dp.id] = dp
        # Bersihkan flow lama supaya setiap run mulai dari kondisi yang sama
        dp.send_msg(parser.OFPFlowMod(
            datapath=dp, command=ofp.OFPFC_DELETE, table_id=ofp.OFPTT_ALL,
            out_port=ofp.OFPP_ANY, out_group=ofp.OFPG_ANY,
            match=parser.OFPMatch()))
        # Minta daftar port untuk memetakan nama ke nomor port
        dp.send_msg(parser.OFPPortDescStatsRequest(dp, 0))

    @set_ev_cls(ofp_event.EventOFPPortDescStatsReply, MAIN_DISPATCHER)
    def on_port_desc(self, ev):
        dp = ev.msg.datapath
        names = {}
        for p in ev.msg.body:
            name = p.name.decode() if isinstance(p.name, bytes) else p.name
            names[name] = p.port_no
        self.port_no[dp.id] = names
        self.logger.info('OVS%s tersambung (%d port)', dp.id, len(names))
        self.install_routes(dp)

    @set_ev_cls(ofp_event.EventOFPPacketIn, MAIN_DISPATCHER)
    def on_packet_in(self, ev):
        msg = ev.msg
        pkt = packet.Packet(msg.data)
        a = pkt.get_protocol(arp.arp)
        if a is None:
            return
        self.arp_table[a.src_ip] = a.src_mac
        if a.dst_ip not in HOSTS:
            return

        known = a.dst_ip in self.arp_table and a.src_ip in HOSTS
        if a.opcode == arp.ARP_REQUEST and known:
            # Proxy ARP: controller menjawab atas nama host tujuan
            dst_mac = self.arp_table[a.dst_ip]
            reply = packet.Packet()
            reply.add_protocol(ethernet.ethernet(
                ethertype=ether_types.ETH_TYPE_ARP, dst=a.src_mac, src=dst_mac))
            reply.add_protocol(arp.arp(
                opcode=arp.ARP_REPLY, src_mac=dst_mac, src_ip=a.dst_ip,
                dst_mac=a.src_mac, dst_ip=a.src_ip))
            reply.serialize()
            src_dpid, src_port = HOSTS[a.src_ip]
            self.send_packet(src_dpid, src_port, reply.data)
        else:
            # Tujuan belum dikenal, atau ini ARP reply:
            # antar langsung ke port host tujuan tanpa flooding
            dst_dpid, dst_port = HOSTS[a.dst_ip]
            self.send_packet(dst_dpid, dst_port, msg.data)
