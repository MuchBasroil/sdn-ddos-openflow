# -*- coding: utf-8 -*-
"""
sdn_ddos.py
Lightweight Two-Stage DDoS Detection and Path-Aware Mitigation
Using OpenFlow Traffic Statistics in SDN.

Satu aplikasi Ryu untuk baseline dan metode usulan, dipilih lewat
environment variable saat menjalankan ryu-manager:

  METHOD=baseline   threshold statis per flow (src, dst, proto, dst port) + drop
  METHOD=proposed   Tahap 1 EWMA per tujuan + Tahap 2 per sumber
                    + meter + reroute ke Path B

  Ablation (hanya berlaku untuk METHOD=proposed):
  NO_STAGE2=1    tanpa Tahap 2 (sumber dengan pps terbesar langsung dimitigasi)
  FIXED_POLL=1   polling tetap 2 s
  NO_REROUTE=1   mitigasi hanya meter, tanpa pindah jalur

  RUN_ID=S3A_P_r1   nama run, dipakai sebagai nama folder log
  LOG_DIR=/root/app/logs

Contoh:
  METHOD=proposed RUN_ID=S3A_P_r1 \
  ryu-manager --ofp-tcp-listen-port 6653 /root/app/sdn_ddos.py
"""
from __future__ import division

import csv
import os
import time

from ryu.base import app_manager
from ryu.controller import ofp_event
from ryu.controller.handler import CONFIG_DISPATCHER, MAIN_DISPATCHER, set_ev_cls
from ryu.lib import hub
from ryu.lib.packet import packet, ethernet, arp, ipv4, tcp, udp, ether_types
from ryu.ofproto import ofproto_v1_3

# ----------------------------------------------------------------------
# Topologi
# ----------------------------------------------------------------------
HOSTS = {
    '10.0.0.1': (1, 'eth1'),   # H1, client normal
    '10.0.0.2': (1, 'eth2'),   # H2, penyerang
    '10.0.0.3': (4, 'eth3'),   # H3, server korban
    '10.0.0.4': (4, 'eth4'),   # H4, server kedua
}
LEFT = ('10.0.0.1', '10.0.0.2')
RIGHT = ('10.0.0.3', '10.0.0.4')
EDGE_UPLINK = {
    'A': {1: 'eth3', 4: 'eth1'},   # Path A lewat OVS2 (bottleneck)
    'B': {1: 'eth4', 4: 'eth2'},   # Path B lewat OVS3 (alternatif)
}
TRANSIT = {
    2: {'left': 'eth1', 'right': 'eth2'},
    3: {'left': 'eth1', 'right': 'eth2'},
}
INGRESS_DPID = 1                # semua trafik dari H1/H2 masuk lewat OVS1
INGRESS_PORTS = ('eth1', 'eth2')

# ----------------------------------------------------------------------
# Parameter
# ----------------------------------------------------------------------
PRIO_ROUTE = 10      # jalur proaktif per IP tujuan
PRIO_PUNT = 15       # paket IP baru dari host dikirim ke controller
PRIO_FLOW = 20       # flow reaktif yang dipantau statistiknya
PRIO_METER = 25      # flow penyerang yang dibatasi meter (usulan)
PRIO_ARP = 20
PRIO_BLOCK = 30      # drop sumber (baseline)
FLOW_IDLE = 10       # detik, flow reaktif dihapus jika tidak aktif

# Baseline
BASE_POLL = 2.0          # detik
BASE_THRESHOLD = 600.0   # paket per detik per flow
BASE_BLOCK_TIME = 60     # detik

# Metode usulan
POLL_SLOW = 5.0          # detik, saat jaringan tenang
POLL_FAST = 1.0          # detik, saat Tahap 1 curiga
WARMUP = 60.0            # detik, EWMA belajar pola normal
EWMA_ALPHA = 0.2
K_SIGMA = 3.0
SIGMA_MIN = 30.0         # pps, batas bawah sigma agar threshold tidak terlalu ketat
CONSECUTIVE = 2          # jumlah polling berturut-turut di atas threshold
SHARE_TH = 0.5           # porsi trafik sumber terhadap total trafik ke korban
SIZE_TH = 300.0          # byte, rata-rata ukuran paket di bawah ini dianggap flood
METER_KBPS = 100         # batas laju sumber penyerang
RELEASE_AFTER = 30.0     # detik tenang sebelum mitigasi dilepas
CALM_PPS = 50.0          # pps sumber yang dimeter di bawah ini dianggap sudah berhenti menyerang


def env_flag(name):
    return os.environ.get(name, '0') not in ('0', '', 'false', 'False')


class SdnDdos(app_manager.RyuApp):
    OFP_VERSIONS = [ofproto_v1_3.OFP_VERSION]

    def __init__(self, *args, **kwargs):
        super(SdnDdos, self).__init__(*args, **kwargs)
        self.method = os.environ.get('METHOD', 'proposed')
        self.no_stage2 = env_flag('NO_STAGE2')
        self.fixed_poll = env_flag('FIXED_POLL')
        self.no_reroute = env_flag('NO_REROUTE')
        self.run_id = os.environ.get('RUN_ID', 'test')

        self.datapaths = {}
        self.port_no = {}
        self.arp_table = {}
        self.path_to = dict((ip, 'A') for ip in HOSTS)

        # status monitor dan detektor
        self.t0 = time.time()
        self.interval = BASE_POLL if self.method == 'baseline' else POLL_SLOW
        if self.method == 'proposed' and self.fixed_poll:
            self.interval = BASE_POLL
        self.pending = []
        self.prev_counts = {}     # kunci flow -> (paket, byte)
        self.prev_time = None
        self.ewma = dict((ip, {'mu': None, 'var': 0.0, 'hits': 0}) for ip in RIGHT)
        self.alarm = dict((ip, False) for ip in RIGHT)
        self.mitigated = {}       # dst -> set(src)
        self.calm_since = {}      # dst -> waktu mulai tenang
        self.blocked = {}         # baseline: src -> waktu blok berakhir
        self.stats_requests = 0
        self.cpu_prev = (sum(os.times()[:2]), time.time())

        self._open_logs()
        self.log_event('start', note='method=%s no_stage2=%d fixed_poll=%d no_reroute=%d' % (
            self.method, self.no_stage2, self.fixed_poll, self.no_reroute))
        self.logger.info('Mode: %s (run %s)', self.method, self.run_id)
        hub.spawn(self._poll_loop)

    # ------------------------------------------------------------------
    # Logger CSV
    # ------------------------------------------------------------------
    def _open_logs(self):
        base = os.environ.get('LOG_DIR', '/root/app/logs')
        self.log_dir = os.path.join(base, self.run_id)
        if not os.path.isdir(self.log_dir):
            os.makedirs(self.log_dir)
        self.f_events = open(os.path.join(self.log_dir, 'events.csv'), 'w')
        self.f_stats = open(os.path.join(self.log_dir, 'stats.csv'), 'w')
        self.w_events = csv.writer(self.f_events)
        self.w_stats = csv.writer(self.f_stats)
        self.w_events.writerow(['epoch', 't', 'event', 'src', 'dst', 'value', 'note'])
        self.w_stats.writerow(['epoch', 't', 'level', 'src', 'dst', 'pps', 'avg_size',
                               'mu', 'sigma', 'threshold', 'alarm', 'interval',
                               'cpu_pct', 'stats_requests'])

    def log_event(self, event, src='', dst='', value='', note=''):
        now = time.time()
        self.w_events.writerow(['%.3f' % now, '%.3f' % (now - self.t0), event,
                                src, dst, value, note])
        self.f_events.flush()

    def log_stats(self, row):
        self.w_stats.writerow(row)
        self.f_stats.flush()

    def cpu_percent(self):
        cpu, wall = sum(os.times()[:2]), time.time()
        pcpu, pwall = self.cpu_prev
        self.cpu_prev = (cpu, wall)
        if wall - pwall <= 0:
            return 0.0
        return 100.0 * (cpu - pcpu) / (wall - pwall)

    # ------------------------------------------------------------------
    # Utilitas OpenFlow
    # ------------------------------------------------------------------
    def add_flow(self, dp, priority, match, actions, idle=0, hard=0, meter_id=None):
        ofp, parser = dp.ofproto, dp.ofproto_parser
        inst = []
        if meter_id is not None:
            inst.append(parser.OFPInstructionMeter(meter_id))
        if actions:
            inst.append(parser.OFPInstructionActions(ofp.OFPIT_APPLY_ACTIONS, actions))
        dp.send_msg(parser.OFPFlowMod(
            datapath=dp, priority=priority, match=match, instructions=inst,
            idle_timeout=idle, hard_timeout=hard))

    def delete_flows(self, dp, match):
        ofp, parser = dp.ofproto, dp.ofproto_parser
        dp.send_msg(parser.OFPFlowMod(
            datapath=dp, command=ofp.OFPFC_DELETE, table_id=ofp.OFPTT_ALL,
            out_port=ofp.OFPP_ANY, out_group=ofp.OFPG_ANY, match=match))

    def send_packet(self, dpid, port_name, data):
        dp = self.datapaths.get(dpid)
        ports = self.port_no.get(dpid, {})
        if dp is None or port_name not in ports:
            return
        ofp, parser = dp.ofproto, dp.ofproto_parser
        dp.send_msg(parser.OFPPacketOut(
            datapath=dp, buffer_id=ofp.OFP_NO_BUFFER, in_port=ofp.OFPP_CONTROLLER,
            actions=[parser.OFPActionOutput(ports[port_name])], data=data))

    def out_port_name(self, dpid, dst_ip):
        host_dpid, host_port = HOSTS[dst_ip]
        if dpid == host_dpid:
            return host_port
        if dpid in (1, 4):
            return EDGE_UPLINK[self.path_to[dst_ip]][dpid]
        return TRANSIT[dpid]['right' if dst_ip in RIGHT else 'left']

    def install_routes(self, dp):
        ofp, parser = dp.ofproto, dp.ofproto_parser
        dpid = dp.id
        for ip in sorted(HOSTS):
            port = self.port_no[dpid].get(self.out_port_name(dpid, ip))
            if port is None:
                continue
            match = parser.OFPMatch(eth_type=ether_types.ETH_TYPE_IP, ipv4_dst=ip)
            self.add_flow(dp, PRIO_ROUTE, match, [parser.OFPActionOutput(port)])
        if dpid in (1, 4):
            match = parser.OFPMatch(eth_type=ether_types.ETH_TYPE_ARP)
            self.add_flow(dp, PRIO_ARP, match, [parser.OFPActionOutput(
                ofp.OFPP_CONTROLLER, ofp.OFPCML_NO_BUFFER)])
        if dpid == INGRESS_DPID:
            # paket IP baru dari host dikirim ke controller agar dibuat flow yang dipantau
            for name in INGRESS_PORTS:
                in_port = self.port_no[dpid].get(name)
                if in_port is None:
                    continue
                match = parser.OFPMatch(in_port=in_port, eth_type=ether_types.ETH_TYPE_IP)
                self.add_flow(dp, PRIO_PUNT, match, [parser.OFPActionOutput(
                    ofp.OFPP_CONTROLLER, ofp.OFPCML_NO_BUFFER)])

    def set_path(self, dst_ip, path):
        if self.path_to[dst_ip] == path:
            return
        self.path_to[dst_ip] = path
        dp1 = self.datapaths.get(INGRESS_DPID)
        if dp1 is not None:
            # hapus flow lama menuju dst (dibuat ulang lewat jalur baru)
            self.delete_flows(dp1, dp1.ofproto_parser.OFPMatch(
                eth_type=ether_types.ETH_TYPE_IP, ipv4_dst=dst_ip))
        for dpid in (1, 4):
            dp = self.datapaths.get(dpid)
            if dp is not None and dpid in self.port_no:
                self.install_routes(dp)
        self.log_event('reroute', dst=dst_ip, value=path)
        self.logger.info('Jalur menuju %s dipindah ke Path %s', dst_ip, path)

    # ------------------------------------------------------------------
    # Event OpenFlow
    # ------------------------------------------------------------------
    @set_ev_cls(ofp_event.EventOFPSwitchFeatures, CONFIG_DISPATCHER)
    def on_features(self, ev):
        dp = ev.msg.datapath
        ofp, parser = dp.ofproto, dp.ofproto_parser
        self.datapaths[dp.id] = dp
        self.delete_flows(dp, parser.OFPMatch())
        dp.send_msg(parser.OFPMeterMod(dp, command=ofp.OFPMC_DELETE,
                                       flags=0, meter_id=ofp.OFPM_ALL))
        dp.send_msg(parser.OFPPortDescStatsRequest(dp, 0))

    @set_ev_cls(ofp_event.EventOFPPortDescStatsReply, MAIN_DISPATCHER)
    def on_port_desc(self, ev):
        dp = ev.msg.datapath
        names = {}
        for p in ev.msg.body:
            name = p.name.decode() if isinstance(p.name, bytes) else p.name
            names[name] = p.port_no
        self.port_no[dp.id] = names
        self.install_routes(dp)
        self.logger.info('OVS%s tersambung (%d port)', dp.id, len(names))

    @set_ev_cls(ofp_event.EventOFPPacketIn, MAIN_DISPATCHER)
    def on_packet_in(self, ev):
        msg = ev.msg
        dp = msg.datapath
        pkt = packet.Packet(msg.data)
        a = pkt.get_protocol(arp.arp)
        if a is not None:
            self.handle_arp(a, msg.data)
            return
        ip = pkt.get_protocol(ipv4.ipv4)
        if ip is None or dp.id != INGRESS_DPID or ip.dst not in HOSTS:
            return
        self.handle_new_flow(dp, pkt, ip, msg.data)

    def handle_arp(self, a, data):
        self.arp_table[a.src_ip] = a.src_mac
        if a.dst_ip not in HOSTS:
            return
        if a.opcode == arp.ARP_REQUEST and a.dst_ip in self.arp_table and a.src_ip in HOSTS:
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
            dst_dpid, dst_port = HOSTS[a.dst_ip]
            self.send_packet(dst_dpid, dst_port, data)

    def handle_new_flow(self, dp, pkt, ip, data):
        """Buat flow yang dipantau di OVS1 untuk paket IP baru dari host."""
        parser = dp.ofproto_parser
        out_name = self.out_port_name(dp.id, ip.dst)
        out_port = self.port_no[dp.id].get(out_name)
        if out_port is None:
            return
        fields = dict(eth_type=ether_types.ETH_TYPE_IP, ipv4_src=ip.src, ipv4_dst=ip.dst)
        if self.method == 'baseline':
            fields['ip_proto'] = ip.proto
            t = pkt.get_protocol(tcp.tcp)
            u = pkt.get_protocol(udp.udp)
            if t is not None:
                fields['tcp_dst'] = t.dst_port
            elif u is not None:
                fields['udp_dst'] = u.dst_port
        actions = [parser.OFPActionOutput(out_port)]
        self.add_flow(dp, PRIO_FLOW, parser.OFPMatch(**fields), actions, idle=FLOW_IDLE)
        self.send_packet(dp.id, out_name, data)

    # ------------------------------------------------------------------
    # Monitor
    # ------------------------------------------------------------------
    def _poll_loop(self):
        last = 0.0
        while True:
            # Cek setiap 0,25 s agar perubahan interval (5 s ke 1 s) langsung berlaku,
            # tanpa menunggu sisa tidur interval sebelumnya.
            now = time.time()
            if now - last >= self.interval:
                last = now
                dp = self.datapaths.get(INGRESS_DPID)
                if dp is not None and INGRESS_DPID in self.port_no:
                    parser, ofp = dp.ofproto_parser, dp.ofproto
                    self.pending = []
                    self.stats_requests += 1
                    dp.send_msg(parser.OFPFlowStatsRequest(
                        dp, 0, ofp.OFPTT_ALL, ofp.OFPP_ANY, ofp.OFPG_ANY, 0, 0,
                        parser.OFPMatch(eth_type=ether_types.ETH_TYPE_IP)))
            hub.sleep(0.25)

    @set_ev_cls(ofp_event.EventOFPFlowStatsReply, MAIN_DISPATCHER)
    def on_flow_stats(self, ev):
        msg = ev.msg
        self.pending.extend(msg.body)
        if msg.flags & msg.datapath.ofproto.OFPMPF_REPLY_MORE:
            return
        self.process_stats(self.pending, time.time())

    def process_stats(self, body, now):
        counts = {}
        for s in body:
            if s.priority not in (PRIO_FLOW, PRIO_METER):
                continue
            m = s.match
            key = (m.get('ipv4_src'), m.get('ipv4_dst'), m.get('ip_proto'),
                   m.get('tcp_dst') or m.get('udp_dst'), s.priority)
            counts[key] = (s.packet_count, s.byte_count)

        if self.prev_time is None:
            self.prev_counts, self.prev_time = counts, now
            return
        dt = now - self.prev_time
        if dt <= 0:
            return

        flows = []   # (src, dst, proto, dport, pps, bps, priority)
        for key, (pk, by) in counts.items():
            ppk, pby = self.prev_counts.get(key, (0, 0))
            dpk = pk - ppk if pk >= ppk else pk
            dby = by - pby if by >= pby else by
            flows.append((key[0], key[1], key[2], key[3], dpk / dt, dby / dt, key[4]))
        self.prev_counts, self.prev_time = counts, now

        if self.method == 'baseline':
            self.detect_baseline(flows, now)
        else:
            self.detect_proposed(flows, now)

    # ------------------------------------------------------------------
    # Baseline: threshold statis per flow + drop
    # ------------------------------------------------------------------
    def detect_baseline(self, flows, now):
        cpu = self.cpu_percent()
        dp = self.datapaths.get(INGRESS_DPID)
        for src, dst, proto, dport, pps, bps, prio in flows:
            alarm = pps > BASE_THRESHOLD
            size = bps / pps if pps > 0 else 0.0
            self.log_stats(['%.3f' % now, '%.3f' % (now - self.t0), 'flow', src, dst,
                            '%.1f' % pps, '%.1f' % size, '', '', BASE_THRESHOLD,
                            int(alarm), self.interval, '%.1f' % cpu, self.stats_requests])
            if alarm and self.blocked.get(src, 0) < now and dp is not None:
                parser = dp.ofproto_parser
                match = parser.OFPMatch(eth_type=ether_types.ETH_TYPE_IP, ipv4_src=src)
                self.add_flow(dp, PRIO_BLOCK, match, [], hard=BASE_BLOCK_TIME)
                self.blocked[src] = now + BASE_BLOCK_TIME
                self.log_event('alarm', src, dst, '%.1f' % pps,
                               'proto=%s dport=%s' % (proto, dport))
                self.log_event('mitigate', src, dst, 'drop')
                self.logger.info('[baseline] %s diblok (%.0f pps ke %s)', src, pps, dst)

    # ------------------------------------------------------------------
    # Metode usulan
    # ------------------------------------------------------------------
    def detect_proposed(self, flows, now):
        cpu = self.cpu_percent()
        warm = (now - self.t0) < WARMUP
        per_dst = dict((ip, 0.0) for ip in RIGHT)
        per_src = {}
        metered = dict((ip, 0.0) for ip in RIGHT)   # pps dari sumber yang sedang dimeter
        for src, dst, proto, dport, pps, bps, prio in flows:
            if dst not in per_dst:
                continue
            per_dst[dst] += pps
            if prio == PRIO_METER:
                metered[dst] += pps
            k = (src, dst)
            a, b = per_src.get(k, (0.0, 0.0))
            per_src[k] = (a + pps, b + bps)

        any_alarm = False
        for dst in RIGHT:
            x = per_dst[dst]
            e = self.ewma[dst]
            if e['mu'] is None:
                e['mu'] = x
            sigma = max(e['var'] ** 0.5, SIGMA_MIN)
            thr = e['mu'] + K_SIGMA * sigma
            over = (not warm) and x > thr
            e['hits'] = e['hits'] + 1 if over else 0
            stage1 = e['hits'] >= CONSECUTIVE

            if stage1 and not self.alarm[dst]:
                self.log_event('alarm', dst=dst, value='%.1f' % x, note='thr=%.1f' % thr)
            self.alarm[dst] = stage1
            any_alarm = any_alarm or over

            self.log_stats(['%.3f' % now, '%.3f' % (now - self.t0), 'dst', '', dst,
                            '%.1f' % x, '', '%.1f' % e['mu'], '%.1f' % sigma,
                            '%.1f' % thr, int(stage1), self.interval, '%.1f' % cpu,
                            self.stats_requests])

            # Tahap 2 hanya berjalan jika Tahap 1 menyala. Jika Tahap 2 tidak
            # menemukan penyerang, kenaikan dianggap perubahan trafik yang sah
            # (misalnya flash crowd atau efek reroute) dan EWMA boleh belajar.
            benign = False
            if stage1:
                flagged = self.stage2(dst, x, per_src, now)
                benign = flagged == 0 and not self.mitigated.get(dst)
                if benign:
                    self.log_event('benign_shift', dst=dst, value='%.1f' % x)
                    e['hits'] = 0

            if (not over or benign) and not self.mitigated.get(dst):
                diff = x - e['mu']
                e['mu'] += EWMA_ALPHA * diff
                e['var'] = (1 - EWMA_ALPHA) * (e['var'] + EWMA_ALPHA * diff * diff)

            # Pelepasan mitigasi: dinilai dari laju sumber yang sedang dimeter,
            # bukan total trafik ke korban (trafik sah bisa naik setelah reroute).
            if self.mitigated.get(dst):
                self.log_stats(['%.3f' % now, '%.3f' % (now - self.t0), 'metered', '', dst,
                                '%.1f' % metered[dst], '', '', '', CALM_PPS, '',
                                self.interval, '', self.stats_requests])
                if metered[dst] > CALM_PPS:
                    self.calm_since.pop(dst, None)
                else:
                    self.calm_since.setdefault(dst, now)
                    if now - self.calm_since[dst] >= RELEASE_AFTER:
                        self.release(dst)

        # polling adaptif
        if not self.fixed_poll:
            fast = any_alarm or any(self.mitigated.get(d) for d in RIGHT)
            new = POLL_FAST if fast else POLL_SLOW
            if new != self.interval:
                self.log_event('poll_interval', value=new)
                self.interval = new

    def stage2(self, dst, total, per_src, now):
        cands = [(src, pps, bps) for (src, d), (pps, bps) in per_src.items()
                 if d == dst and pps > 0]
        if not cands:
            return 0
        flagged = []
        if self.no_stage2:
            flagged = [max(cands, key=lambda c: c[1])]
        else:
            for src, pps, bps in cands:
                share = pps / total if total > 0 else 0.0
                size = bps / pps
                self.log_stats(['%.3f' % now, '%.3f' % (now - self.t0), 'src', src, dst,
                                '%.1f' % pps, '%.1f' % size, '', '', '', '', self.interval,
                                '', self.stats_requests])
                if share > SHARE_TH and size < SIZE_TH:
                    flagged.append((src, pps, bps))
        for src, pps, bps in flagged:
            if src not in self.mitigated.get(dst, set()):
                self.log_event('confirm', src, dst, '%.1f' % pps,
                               'size=%.1f' % (bps / pps))
                self.mitigate(src, dst)
        return len(flagged)

    def mitigate(self, src, dst):
        dp = self.datapaths.get(INGRESS_DPID)
        if dp is None:
            return
        ofp, parser = dp.ofproto, dp.ofproto_parser
        if not self.no_reroute:
            self.set_path(dst, 'B')
        meter_id = 100 + int(src.split('.')[-1])
        band = parser.OFPMeterBandDrop(rate=METER_KBPS, burst_size=10)
        dp.send_msg(parser.OFPMeterMod(dp, command=ofp.OFPMC_ADD,
                                       flags=ofp.OFPMF_KBPS, meter_id=meter_id,
                                       bands=[band]))
        out_port = self.port_no[dp.id][self.out_port_name(dp.id, dst)]
        match = parser.OFPMatch(eth_type=ether_types.ETH_TYPE_IP, ipv4_src=src, ipv4_dst=dst)
        self.add_flow(dp, PRIO_METER, match, [parser.OFPActionOutput(out_port)],
                      meter_id=meter_id)
        self.mitigated.setdefault(dst, set()).add(src)
        self.log_event('mitigate', src, dst, 'meter_%dkbps' % METER_KBPS)
        self.logger.info('[usulan] %s dibatasi meter ke %s', src, dst)

    def release(self, dst):
        dp = self.datapaths.get(INGRESS_DPID)
        if dp is None:
            return
        ofp, parser = dp.ofproto, dp.ofproto_parser
        for src in self.mitigated.get(dst, set()):
            self.delete_flows(dp, parser.OFPMatch(
                eth_type=ether_types.ETH_TYPE_IP, ipv4_src=src, ipv4_dst=dst))
            dp.send_msg(parser.OFPMeterMod(dp, command=ofp.OFPMC_DELETE, flags=0,
                                           meter_id=100 + int(src.split('.')[-1])))
            self.log_event('release', src, dst)
        self.mitigated[dst] = set()
        self.calm_since.pop(dst, None)
        self.set_path(dst, 'A')
        self.logger.info('[usulan] mitigasi ke %s dilepas', dst)
