# -*- coding: utf-8 -*-
"""
analyze.py
Mengolah hasil eksperimen SDN DDoS (folder dataset/) menjadi tabel dan grafik.

Masukan : dataset/<RUN_ID>/summary.txt dan meta.txt untuk setiap run
          (RUN_ID = <SKENARIO>_<KODE>_r<seed>, contoh S3A_P_r1)
Keluaran: results/per_run.csv            satu baris per run
          results/summary_by_condition.csv  mean, SD, 95% CI per skenario x metode
          results/improvement.csv        persentase perubahan usulan vs baseline
          figures/throughput_attack.png, rtt_attack.png, cpu_attack.png, detection_delay.png

Kode metode: B = baseline, P = proposed (usulan),
             NS = tanpa Tahap 2, FP = polling tetap, NR = tanpa reroute (ablation)

Jalankan dari folder utama repositori:
    python3 analyze.py
    python3 analyze.py --data dataset --out results --fig figures
"""
import argparse
import csv
import math
import os
import re
import statistics as st

METHOD_NAME = {"B": "baseline", "P": "proposed", "NS": "no_stage2",
               "FP": "fixed_poll", "NR": "no_reroute"}
SCEN_ORDER = ["S1", "S2", "S3A", "S3B", "S3C"]
METHOD_ORDER = ["B", "P", "NS", "FP", "NR"]
RUN_RE = re.compile(r"^(S1|S2|S3A|S3B|S3C)_(B|P|NS|FP|NR)_r(\d+)$")

# nilai t (dua sisi, 95%) untuk df kecil; df > 30 pakai 1.96
T95 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447, 7: 2.365,
       8: 2.306, 9: 2.262, 10: 2.228, 15: 2.131, 20: 2.086, 30: 2.042}


def t95(df):
    if df <= 0:
        return float("nan")
    keys = sorted(k for k in T95 if k <= df)
    return T95[keys[-1]] if df <= 30 else 1.96


def num(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None


def parse_summary(path):
    """Membaca summary.txt hasil run_experiment.sh."""
    out = {}
    section = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f:
            line = raw.strip()
            if not line:
                continue
            if line.startswith("=="):
                low = line.lower()
                if "event" in low:
                    section = "ev"
                elif "throughput" in low:
                    section = "thr"
                elif "rtt" in low:
                    section = "rtt"
                elif "cpu" in low:
                    section = "cpu"
                elif "stats request" in low:
                    m = re.search(r"(\d+)", line)
                    out["stats_requests"] = int(m.group(1)) if m else None
                    section = None
                else:
                    section = None
                continue
            if line.startswith("false alarm"):
                out["false_alarm_pre"] = num(line.split(":")[-1].strip())
                continue
            parts = line.split()
            key = parts[0]
            if section == "ev" and len(parts) >= 2:
                out["ev_" + key] = num(parts[1])          # '-' -> None
            elif section in ("thr", "cpu") and len(parts) >= 2:
                out["%s_%s" % (section, key)] = num(parts[1])
            elif section == "rtt":
                m = re.search(r"rtt=([\d.]+)", line)
                r = re.search(r"reply=(\d+)/(\d+)", line)
                out["rtt_" + key] = float(m.group(1)) if m else None
                if r and int(r.group(2)) > 0:
                    out["loss_" + key] = 100.0 * (1 - int(r.group(1)) / int(r.group(2)))
    return out


def load_runs(data_dir):
    rows = []
    for name in sorted(os.listdir(data_dir)):
        m = RUN_RE.match(name)
        summ = os.path.join(data_dir, name, "summary.txt")
        if not m or not os.path.isfile(summ):
            continue
        scen, code, seed = m.group(1), m.group(2), int(m.group(3))
        rec = {"run_id": name, "scenario": scen, "method": METHOD_NAME[code],
               "code": code, "seed": seed}
        rec.update(parse_summary(summ))
        attack = scen.startswith("S3")
        rec["detected"] = (1 if rec.get("ev_alarm") is not None else 0) if attack else None
        rec["detect_delay_s"] = rec.get("ev_alarm") if attack else None
        rows.append(rec)
    return rows


METRICS = [("thr_attack", "Throughput saat serangan/beban (Mbit/s)"),
           ("thr_pre", "Throughput sebelum (Mbit/s)"),
           ("thr_post", "Throughput sesudah (Mbit/s)"),
           ("rtt_attack", "RTT saat serangan/beban (ms)"),
           ("loss_attack", "Packet loss saat serangan/beban (%)"),
           ("cpu_attack", "CPU controller saat serangan/beban (%)"),
           ("detect_delay_s", "Waktu deteksi (s)"),
           ("detected", "Deteksi berhasil (proporsi)"),
           ("false_alarm_pre", "False alarm sebelum serangan"),
           ("stats_requests", "Jumlah stats request")]


def describe(vals):
    vals = [v for v in vals if v is not None]
    n = len(vals)
    if n == 0:
        return n, None, None, None
    mean = st.mean(vals)
    sd = st.stdev(vals) if n > 1 else 0.0
    ci = t95(n - 1) * sd / math.sqrt(n) if n > 1 else float("nan")
    return n, mean, sd, ci


def r(x, d=2):
    return "" if x is None or (isinstance(x, float) and math.isnan(x)) else round(x, d)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="dataset")
    ap.add_argument("--out", default="results")
    ap.add_argument("--fig", default="figures")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)

    rows = load_runs(a.data)
    if not rows:
        raise SystemExit("Tidak ada run yang terbaca di %s" % a.data)
    print("Run terbaca: %d" % len(rows))

    keys = ["run_id", "scenario", "method", "seed", "detected", "detect_delay_s",
            "false_alarm_pre", "thr_pre", "thr_attack", "thr_post", "rtt_pre",
            "rtt_attack", "rtt_post", "loss_attack", "cpu_pre", "cpu_attack",
            "cpu_post", "ev_mitigate", "ev_reroute", "ev_release", "stats_requests"]
    with open(os.path.join(a.out, "per_run.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(keys)
        for x in rows:
            w.writerow([r(x.get(k)) if isinstance(x.get(k), float) else x.get(k, "") for k in keys])

    groups = {}
    for x in rows:
        groups.setdefault((x["scenario"], x["code"]), []).append(x)

    summ = []
    with open(os.path.join(a.out, "summary_by_condition.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["scenario", "method", "metric", "n", "mean", "sd", "ci95"])
        for s in SCEN_ORDER:
            for c in METHOD_ORDER:
                g = groups.get((s, c))
                if not g:
                    continue
                for k, _ in METRICS:
                    n, mean, sd, ci = describe([x.get(k) for x in g])
                    if n == 0:
                        continue
                    w.writerow([s, METHOD_NAME[c], k, n, r(mean, 3), r(sd, 3), r(ci, 3)])
                    summ.append((s, c, k, mean))
    means = {(s, c, k): m for s, c, k, m in summ}

    with open(os.path.join(a.out, "improvement.csv"), "w", newline="") as f:
        w = csv.writer(f)
        w.writerow(["scenario", "metric", "baseline_mean", "proposed_mean", "change_pct"])
        for s in SCEN_ORDER:
            for k in ("thr_attack", "rtt_attack", "loss_attack", "cpu_attack"):
                b, p = means.get((s, "B", k)), means.get((s, "P", k))
                if b is None or p is None:
                    continue
                pct = (p - b) / b * 100 if b else float("nan")
                w.writerow([s, k, r(b, 3), r(p, 3), r(pct, 1)])

    print("\nRingkasan utama (mean, n = jumlah seed):")
    print("%-4s %-11s %8s %8s %8s %6s %8s" % ("Sken", "Metode", "Thr", "RTT", "CPU", "Det", "t_det"))
    for s in SCEN_ORDER:
        for c in METHOD_ORDER:
            if (s, c) not in groups:
                continue
            g = lambda k: means.get((s, c, k))
            print("%-4s %-11s %8s %8s %8s %6s %8s" % (
                s, METHOD_NAME[c], r(g("thr_attack")), r(g("rtt_attack"), 1),
                r(g("cpu_attack"), 1), r(g("detected")), r(g("detect_delay_s"))))

    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("\nmatplotlib tidak terpasang, grafik dilewati (pip install matplotlib).")
        return
    os.makedirs(a.fig, exist_ok=True)

    def bar(metric, ylabel, fname, codes=("B", "P"), scens=SCEN_ORDER):
        fig, ax = plt.subplots(figsize=(6.4, 3.4), dpi=200)
        width = 0.8 / len(codes)
        colors = {"B": "#9aa5b1", "P": "#1f6feb", "NS": "#f0a030", "FP": "#7a5cc4", "NR": "#2e9e6b"}
        for i, c in enumerate(codes):
            xs, ms, es = [], [], []
            for j, s in enumerate(scens):
                g = groups.get((s, c))
                if not g:
                    continue
                n, m, sd, ci = describe([x.get(metric) for x in g])
                if n == 0:
                    continue
                xs.append(j + (i - (len(codes) - 1) / 2) * width)
                ms.append(m)
                es.append(0 if ci is None or math.isnan(ci) else ci)
            ax.bar(xs, ms, width, yerr=es, capsize=3, label=METHOD_NAME[c], color=colors[c])
        ax.set_xticks(range(len(scens)))
        ax.set_xticklabels(scens)
        ax.set_ylabel(ylabel)
        ax.spines[["top", "right"]].set_visible(False)
        ax.legend(frameon=False, fontsize=8)
        fig.tight_layout()
        fig.savefig(os.path.join(a.fig, fname))
        plt.close(fig)

    bar("thr_attack", "Throughput H1 (Mbit/s)", "throughput_attack.png")
    bar("rtt_attack", "RTT H1 ke korban (ms)", "rtt_attack.png")
    bar("cpu_attack", "CPU ryu-manager (%)", "cpu_attack.png")
    bar("detect_delay_s", "Waktu deteksi (s)", "detection_delay.png",
        codes=("B", "P", "NS", "FP", "NR"), scens=["S3A", "S3B", "S3C"])
    print("\nGrafik tersimpan di %s/ (error bar = 95%% CI)" % a.fig)


if __name__ == "__main__":
    main()
