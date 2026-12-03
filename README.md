<div align="center">

# 🛡️ Lightweight Two-Stage DDoS Detection and Path-Aware<br>Mitigation Using OpenFlow Traffic Statistics in SDN

**Deteksi DDoS ringan dua tahap berbasis statistik trafik OpenFlow,<br>
dengan mitigasi path-aware menggunakan OpenFlow meter dan reroute.**

![OpenFlow](https://img.shields.io/badge/OpenFlow-1.3-0A66C2)
![Ryu](https://img.shields.io/badge/Controller-Ryu-E95420)
![Open vSwitch](https://img.shields.io/badge/Switch-Open%20vSwitch-4CAF50)
![GNS3](https://img.shields.io/badge/Emulator-GNS3-6E4AFF)
![Python](https://img.shields.io/badge/Python-3-3776AB?logo=python&logoColor=white)
![Runs](https://img.shields.io/badge/Eksperimen-95%20run-success)

[📄 Paper](paper/Paper_SDN_DDoS_IEEE_final.pdf) ·
[📊 Hasil](results/) ·
[🗂️ Dataset](dataset/) ·
[⚙️ Controller](controller/sdn_ddos.py)

*Final project mata kuliah Software Defined Networking (SDN), Magister Teknologi Informasi, UPN "Veteran" Jawa Timur*

</div>

---

## 📌 Ringkasan

DDoS volumetrik dapat menghabiskan kapasitas jalur bottleneck dan membebani controller SDN.
Proyek ini mengusulkan metode yang **tidak memakai deep packet inspection maupun machine
learning**. Metode ini hanya mengandalkan statistik flow yang memang disediakan OpenFlow:

1. **Tahap 1:** mendeteksi anomali trafik per tujuan dengan threshold adaptif EWMA.
2. **Tahap 2:** mengidentifikasi sumber penyerang dari porsi trafik dan ukuran paketnya.
3. **Mitigasi path-aware:** penyerang dibatasi OpenFlow meter, lalu trafik korban
   dipindahkan ke jalur alternatif.
4. **Polling adaptif:** interval polling 5 s saat jaringan tenang dan 1 s saat ada alarm,
   untuk menekan overhead controller.

Evaluasi mencakup **5 skenario, 19 kondisi, dan 95 run** di GNS3 dengan 4 Open vSwitch dan
controller Ryu.

## ✨ Hasil Utama

<div align="center">

| Metrik | Baseline | **Usulan** | Perubahan |
|:---|:---:|:---:|:---:|
| Recall deteksi serangan (S3A–S3C) | 10/15 | **15/15** | S3C: 0/5 → 5/5 |
| Alarm palsu (S1 normal, S2 flash crowd) | 0/10 | **0/10** | — |
| Throughput klien sah saat SYN flood | 4,78 Mbit/s | **13,26 Mbit/s** | **+177,6%** |
| RTT klien sah saat SYN flood | 101,4 ms | **36,5 ms** | **−64,0%** |
| CPU controller saat SYN flood port acak | 90,36% | **0,46%** | **−99,5%** |
| Permintaan statistik saat jaringan normal | ~92 / run | **37 / run** | **−60%** |

</div>

> [!TIP]
> Baseline gagal mendeteksi **SYN flood port acak (S3C)**. Di skenario ini setiap paket
> membentuk flow baru, sehingga laju per flow tidak pernah melewati threshold, sementara
> controller dibanjiri `packet-in` dan CPU-nya naik ke 90%. Metode usulan menghitung trafik
> per **tujuan**, bukan per flow, sehingga serangan ini tetap terdeteksi.

## 📄 Paper

> **Lightweight Two-Stage DDoS Detection and Path-Aware Mitigation Using OpenFlow Traffic Statistics in SDN**<br>
> Muchammad Basroil Billah, Niken Febrinikmah Siharta<br>
> Master Program in Information Technology, Universitas Pembangunan Nasional "Veteran" Jawa Timur

| Format | File |
|:---|:---|
| 📕 PDF | [`paper/Paper_SDN_DDoS_IEEE_final.pdf`](paper/Paper_SDN_DDoS_IEEE_final.pdf) |
| 📘 Word | [`paper/Paper_SDN_DDoS_IEEE_final.docx`](paper/Paper_SDN_DDoS_IEEE_final.docx) |

---

## 📑 Daftar Isi

1. [Arsitektur Sistem](#1-arsitektur-sistem)
2. [Metode](#2-metode)
3. [Desain Eksperimen](#3-desain-eksperimen)
4. [Hasil dan Analisis](#4-hasil-dan-analisis)
5. [Memulai](#5-memulai)
6. [Struktur Repositori](#6-struktur-repositori)
7. [Dataset](#7-dataset)
8. [Konfigurasi Parameter](#8-konfigurasi-parameter)
9. [Keterbatasan dan Pengembangan](#9-keterbatasan-dan-pengembangan)
10. [Penulis dan Kontribusi](#10-penulis-dan-kontribusi)

---

## 1. Arsitektur Sistem

<div align="center">
<img src="figures/fig1_topologi.png" alt="Topologi" width="720">
</div>

Empat Open vSwitch (OpenFlow 1.3) membentuk **dua jalur** antara sisi klien dan sisi server.

```mermaid
flowchart LR
    H1["H1 · Klien sah<br>10.0.0.1"] --> OVS1
    H2["H2 · Penyerang<br>10.0.0.2"] --> OVS1
    OVS1 -- "Path A · 5 Mbit/s · 1 ms<br>(default, bottleneck)" --> OVS2 --> OVS4
    OVS1 -. "Path B · 15 Mbit/s · 5 ms<br>(alternatif)" .-> OVS3 -.-> OVS4
    OVS4 --> H3["H3 · Korban<br>10.0.0.3"]
    OVS4 --> H4["H4 · Server kedua<br>10.0.0.4"]
    C(["Ryu Controller"]) -. "out-of-band<br>192.168.100.0/24" .- OVS1
```

| Komponen | Detail |
|:---|:---|
| Switch | 4 × Open vSwitch, OpenFlow 1.3 |
| Controller | Ryu, satu aplikasi untuk semua varian (`controller/sdn_ddos.py`) |
| Path A | OVS1 → OVS2 → OVS4, 5 Mbit/s, delay 1 ms (default) |
| Path B | OVS1 → OVS3 → OVS4, 15 Mbit/s, delay 5 ms (jalur alternatif) |
| Pembentukan link | `tc netem` (kapasitas, delay, antrian) |
| Manajemen | Jaringan out-of-band 192.168.100.0/24 |

---

## 2. Metode

<div align="center">
<img src="figures/fig2_alur_deteksi.png" alt="Alur deteksi" width="720">
</div>

```mermaid
flowchart TD
    A["Polling statistik flow<br>5 s tenang / 1 s curiga"] --> B{"Tahap 1<br>pps ke tujuan > μ + 3σ<br>2× berturut-turut?"}
    B -- Tidak --> U["Perbarui EWMA"] --> A
    B -- Ya --> C{"Tahap 2<br>porsi sumber > 50%<br>dan ukuran paket < 300 B?"}
    C -- Tidak --> D["benign_shift<br>(lonjakan sah)"] --> U
    C -- Ya --> E["Mitigasi<br>meter 100 kbps pada penyerang<br>+ reroute korban ke Path B"]
    E --> F{"Laju penyerang < 50 pps<br>selama 30 s?"}
    F -- Tidak --> F
    F -- Ya --> G["Lepas mitigasi"] --> A
```

### 2.1 Perbandingan baseline dan usulan

| Aspek | Baseline | Usulan |
|:---|:---|:---|
| Granularitas | Per flow (src, dst, proto, dst port) | Per tujuan (Tahap 1) lalu per sumber (Tahap 2) |
| Threshold | Statis, 600 pps | Adaptif EWMA: μ + 3σ |
| Polling | Tetap 2 s | Adaptif 5 s / 1 s |
| Konfirmasi | — | Porsi trafik dan ukuran paket |
| Tindakan | Drop sumber selama 60 s | Meter 100 kbps dan reroute ke Path B |
| Pelepasan | Timeout | Saat laju penyerang tenang selama 30 s |

### 2.2 Tahap 1: deteksi anomali per tujuan

Total pps ke setiap server dibandingkan dengan threshold adaptif **μ + K·σ** (K = 3). Nilai
μ dan σ dipelajari dengan EWMA (α = 0,2) selama warmup 60 s, dengan σ minimum 30 pps supaya
threshold tidak terlalu ketat. Alarm menyala setelah **2 polling berturut-turut** berada di
atas threshold.

### 2.3 Tahap 2: identifikasi sumber

Tahap ini hanya berjalan saat Tahap 1 alarm. Sebuah sumber dinyatakan penyerang jika
**porsinya lebih dari 50%** trafik ke korban **dan rata-rata ukuran paketnya di bawah
300 byte**. Kalau tidak ada sumber yang memenuhi, kenaikan trafik dianggap sah
(`benign_shift`, misalnya flash crowd), dan EWMA tetap belajar dari pola baru itu.

### 2.4 Mitigasi path-aware dan pelepasan

- **Meter:** penyerang dibatasi OpenFlow meter 100 kbps di switch ingress OVS1. Penyerang
  tidak di-drop total.
- **Reroute:** trafik ke korban dipindahkan dari Path A (bottleneck) ke Path B.
- **Pelepasan:** mitigasi dilepas setelah laju sumber yang dimeter tetap di bawah 50 pps
  selama 30 s. Yang dinilai adalah laju sumber itu, bukan total trafik ke korban, karena
  trafik sah bisa naik setelah reroute.

### 2.5 Varian ablation

| Kode | Environment | Komponen yang dihilangkan |
|:---:|:---|:---|
| `NS` | `NO_STAGE2=1` | Tahap 2. Sumber dengan pps terbesar langsung dimitigasi. |
| `FP` | `FIXED_POLL=1` | Polling adaptif. Polling dibuat tetap 2 s. |
| `NR` | `NO_REROUTE=1` | Reroute. Mitigasi hanya memakai meter. |

---

## 3. Desain Eksperimen

### 3.1 Skenario

| Kode | Trafik dari H2 | Tujuan pengujian |
|:---:|:---|:---|
| **S1** | Tidak ada (normal) | Alarm palsu pada trafik normal |
| **S2** | Flash crowd: iperf3 sah | Alarm palsu pada lonjakan trafik sah |
| **S3A** | SYN flood 1 flow: `hping3 -S -p 80` | Serangan volumetrik TCP |
| **S3B** | UDP flood: `hping3 -2 -p 53` | Serangan volumetrik UDP |
| **S3C** | SYN flood port acak: `hping3 -S -p ++1` | Serangan yang memecah flow |

### 3.2 Timeline satu run

```
t (s)   0                    60          80          110                       180
        |--------------------|-----------|===========|-------------------------|
        |   warmup EWMA      |    pra    | SERANGAN  |          pasca          |
        |<------------ H1: iperf3 + ping ke H3 sepanjang run ----------------->|
```

### 3.3 Matriks

| Skenario | Varian | Seed | Run |
|:---|:---|:---:|:---:|
| S1, S2 | B, P | 5 | 2 × 2 × 5 = 20 |
| S3A, S3B, S3C | B, P, NS, FP, NR | 5 | 3 × 5 × 5 = 75 |
| **Total** | | | **95** |

Nama run mengikuti pola `<SKENARIO>_<KODE>_r<seed>`, misalnya `S3A_P_r1`.
Kodenya: B = baseline, P = usulan, NS / FP / NR = ablation.

---

## 4. Hasil dan Analisis

Nilai berikut adalah rata-rata 5 seed. SD dan 95% CI ada di
[`results/summary_by_condition.csv`](results/summary_by_condition.csv), dan data per run
ada di [`results/per_run.csv`](results/per_run.csv).

### 4.1 Baseline vs usulan

| Skenario | Metode | Terdeteksi | Delay (s) | Throughput (Mbit/s) | RTT (ms) | CPU (%) |
|:---:|:---|:---:|:---:|:---:|:---:|:---:|
| S1 | Baseline | 0 alarm | – | 4,76 | 108,1 | 0,38 |
| S1 | **Usulan** | 0 alarm | – | 4,79 | 112,8 | 0,32 |
| S2 | Baseline | 0 alarm | – | 2,54 | 111,9 | 0,38 |
| S2 | **Usulan** | 0 alarm | – | 2,53 | 113,9 | 0,32 |
| S3A | Baseline | 5/5 | 3,42 | 4,78 | 101,4 | 0,42 |
| S3A | **Usulan** | 5/5 | 4,29 | **13,26** | **36,5** | 0,56 |
| S3B | Baseline | 5/5 | 3,27 | 4,75 | 95,8 | 0,36 |
| S3B | **Usulan** | 5/5 | 4,45 | **13,28** | **32,7** | 0,46 |
| S3C | Baseline | **0/5** | – | 4,48 | 40,1 | **90,36** |
| S3C | **Usulan** | **5/5** | 4,14 | **13,63** | **34,4** | **0,46** |

<sub>Throughput, RTT, dan CPU diukur pada fase serangan (t = 80–110 s), dari sisi klien sah H1.</sub>

<table>
<tr>
<td><img src="figures/throughput_attack.png" alt="Throughput"></td>
<td><img src="figures/rtt_attack.png" alt="RTT"></td>
</tr>
<tr>
<td align="center"><b>Throughput klien sah saat serangan</b></td>
<td align="center"><b>RTT klien sah saat serangan</b></td>
</tr>
<tr>
<td><img src="figures/cpu_attack.png" alt="CPU"></td>
<td><img src="figures/detection_delay.png" alt="Delay deteksi"></td>
</tr>
<tr>
<td align="center"><b>CPU controller saat serangan</b></td>
<td align="center"><b>Delay deteksi</b></td>
</tr>
</table>

### 4.2 Studi ablation

Format tiap sel: S3A / S3B / S3C.

| Varian | Throughput (Mbit/s) | RTT (ms) | Delay deteksi (s) | Permintaan statistik / run |
|:---|:---:|:---:|:---:|:---:|
| **Usulan penuh (P)** | **13,26 / 13,28 / 13,63** | 36,5 / 32,7 / 34,4 | 4,29 / 4,45 / 4,14 | ~85 |
| Tanpa Tahap 2 (NS) | 1,09 / 1,15 / 1,19 | 21,9 / 16,9 / 17,0 | 4,19 / 4,49 / 4,46 | ~83 |
| Polling tetap (FP) | 13,58 / 13,78 / 13,68 | 35,7 / 33,6 / 35,1 | 3,60 / 3,85 / 3,55 | ~93 |
| Tanpa reroute (NR) | 4,66 / 4,66 / 4,66 | 72,0 / 59,6 / 64,5 | 5,19 / 4,54 / 4,21 | ~83 |

### 4.3 Temuan

| # | Temuan | Bukti |
|:---:|:---|:---|
| 1 | **Agregasi per tujuan menutup celah serangan yang memecah flow.** Baseline gagal di S3C dan CPU controller-nya naik ke 90%. | S3C: 0/5 → 5/5, CPU 90,36% → 0,46% |
| 2 | **Reroute adalah sumber utama kenaikan throughput.** Dengan meter saja, throughput tertahan kapasitas Path A. | NR ≈ 4,66 vs P ≈ 13,3 Mbit/s |
| 3 | **Tahap 2 melindungi klien sah.** Tanpa Tahap 2, klien sah H1 ikut dimeter setelah penyerang dibatasi. | NS ≈ 1,1 Mbit/s; `dataset/S3A_NS_r1/events.csv` |
| 4 | **Polling adaptif menekan overhead** dengan biaya delay deteksi sekitar 0,6–0,7 s. | 37 vs ~92 permintaan saat normal |
| 5 | **Tidak ada alarm palsu** pada trafik normal maupun flash crowd. | 0 event `alarm` di semua run S1/S2 |

> [!NOTE]
> Delay deteksi metode usulan sekitar 1 s lebih lambat dari baseline. Ini konsekuensi dari
> syarat 2 polling berturut-turut dan polling tenang 5 s. Sebagai gantinya, metode usulan
> tahan terhadap alarm palsu dan serangan yang memecah flow.

---

## 5. Memulai

### 5.1 Kebutuhan

| Untuk | Kebutuhan |
|:---|:---|
| Eksperimen | GNS3 dan GNS3 VM (diuji di atas VMware) |
| | Image Docker: Ryu (`ryu-manager`), Open vSwitch, host dengan `iperf3`, `hping3`, `ping`, `tcpdump` |
| | Python 3 di GNS3 VM (untuk ringkasan per run) |
| Analisis | Python 3 (library standar) |
| | `matplotlib` (opsional, hanya untuk membuat grafik) |

### 5.2 Langkah

**⓪ Buka topologi di GNS3**

Salin `gns3-project/sdn-ddos.gns3` ke folder proyek GNS3, misalnya
`~/GNS3/projects/sdn-ddos/`, lalu buka lewat **File → Open project**. Topologinya berisi
10 node dan 13 link:

| Node | Tipe | Image Docker |
|:---|:---|:---|
| Ryu | Docker | `osrg/ryu:latest` (volume `/root/app`) |
| OVS1–OVS4 | Docker | `gns3/openvswitch:latest` |
| H1–H4 | Docker | `ipterm-hping:latest` (ipterm + hping3) |
| MGMT | Ethernet switch | Jaringan manajemen out-of-band |

> [!NOTE]
> File `.gns3` hanya menyimpan topologi. Image Docker di atas harus sudah tersedia di
> GNS3 VM. `ipterm-hping` adalah image ipterm yang ditambah `hping3`.

Langkah 1–4 dijalankan di dalam **GNS3 VM**.

**① Pasang controller**

```bash
docker exec -i <container-Ryu> sh -c 'cat > /root/app/sdn_ddos.py' < controller/sdn_ddos.py
```

**② Nyalakan semua node di GNS3, lalu konfigurasi switch dan link**

```bash
./configuration/setup_ovs.sh    # dpid, OpenFlow 1.3, alamat controller OVS1–OVS4
./configuration/set_links.sh    # kapasitas, delay, dan antrian Path A/B via tc netem
```

Pastikan muncul `OVS1 siap` sampai `OVS4 siap` dan baris konfigurasi tc netem Path A/B.

**③ Jalankan satu run**

```bash
./experiment/run_experiment.sh <RUN_ID> <METHOD> <SCENARIO> [EXTRA_ENV]

./experiment/run_experiment.sh uji proposed S3A
./experiment/run_experiment.sh uji baseline S3C
./experiment/run_experiment.sh uji proposed S3A NO_REROUTE=1
```

| Argumen | Nilai |
|:---|:---|
| `METHOD` | `baseline` · `proposed` |
| `SCENARIO` | `S1` · `S2` · `S3A` · `S3B` · `S3C` |
| `EXTRA_ENV` | `NO_STAGE2=1` · `FIXED_POLL=1` · `NO_REROUTE=1` (opsional) |

Hasil tersimpan di `~/sdn_results/<RUN_ID>/`, dengan ringkasan otomatis di `summary.txt`.

**④ Jalankan seluruh matriks (95 run, sekitar 5,5 jam)**

```bash
./experiment/run_all.sh --list                                  # pratinjau daftar run
nohup ./experiment/run_all.sh > ~/sdn_results/console.log 2>&1 &
tail -f ~/sdn_results/run_all.log
```

> [!TIP]
> `run_all.sh` aman diulang. Run yang sudah punya `events.csv` dilewati, dan run yang gagal
> dicoba ulang sekali. Untuk uji cepat, pakai `SEEDS=1 ./experiment/run_all.sh` (19 run).

**⑤ Analisis (dari root repositori)**

```bash
./experiment/pack_results.sh     # di GNS3 VM: arsip ~/sdn_results_*.tar.gz
python3 analyze.py               # dataset/ → results/*.csv + figures/*.png
python3 analyze.py --data dataset --out results --fig figures
```

**⑥ Dokumentasi flow table saat mitigasi**

Jalankan satu run di terminal pertama, lalu jalankan `./experiment/bukti.sh` di terminal
kedua. Script menunggu sampai mitigasi aktif. Setelah itu script menampilkan flow table
OVS1 (meter pada penyerang dan reroute ke Path B) serta meter yang terpasang.

<details>
<summary>📸 Contoh output flow table</summary>
<br>
<img src="figures/doc_flowtable.png" alt="Flow table saat mitigasi">
</details>

---

## 6. Struktur Repositori

```
sdn-ddos-openflow/
├── 📄 README.md
├── 🐍 analyze.py                 # agregasi dataset → results/ + figures/
├── 📁 controller/
│   ├── sdn_ddos.py               # aplikasi Ryu: baseline, usulan, ablation
│   └── fwd_base.py               # forwarding dasar (uji konektivitas)
├── 📁 configuration/             # konfigurasi OVS dan tc netem ⚠️
├── 📁 experiment/
│   ├── run_experiment.sh         # satu run: controller + trafik + serangan + log
│   ├── run_all.sh                # seluruh matriks 95 run (aman diulang)
│   ├── pack_results.sh           # kemas hasil jadi .tar.gz
│   └── bukti.sh                  # dump flow table + meter saat mitigasi
├── 📁 dataset/                   # log mentah 95 run + _uji_awal/
├── 📁 results/                   # per_run.csv, summary_by_condition.csv, improvement.csv
├── 📁 figures/                   # grafik hasil, diagram, dokumentasi
├── 📁 gns3-project/
│   └── sdn-ddos.gns3             # topologi GNS3 (node, link, layout)
└── 📁 paper/                     # paper format IEEE (.pdf, .docx)
```

> [!WARNING]
> `configuration/setup_ovs.sh` dan `configuration/set_links.sh` belum disertakan. Folder
> bertanda ⚠️ saat ini hanya berisi placeholder.

---

## 7. Dataset

Setiap folder `dataset/<RUN_ID>/` berisi log mentah satu run.

| File | Isi |
|:---|:---|
| `meta.txt` | Metode, skenario, env ablation, waktu mulai dan serangan, IP host |
| `events.csv` | Kejadian controller: `alarm`, `confirm`, `mitigate`, `release`, `benign_shift`, `poll_interval` (usulan), `drop` (baseline) |
| `stats.csv` | Statistik tiap polling: pps per tujuan dan per sumber, μ, σ, threshold, alarm, interval, CPU, jumlah permintaan statistik |
| `iperf.json` | Throughput iperf3 H1 → H3 per detik |
| `ping.log` | RTT H1 → H3 |
| `cpu_host.csv` | CPU container controller |
| `attack.log` | Statistik akhir hping3 / iperf3 dari H2 |
| `ryu.log` | Log `ryu-manager` |
| `summary.txt` | Ringkasan metrik fase pra / serangan / pasca |

<details>
<summary>Contoh <code>events.csv</code> (S3A_NS_r1: klien sah ikut dimeter tanpa Tahap 2)</summary>

```csv
epoch,t,event,src,dst,value,note
1791296535.364,96.399,alarm,,10.0.0.3,1186.5,thr=549.9
1791296535.364,96.399,confirm,10.0.0.2,10.0.0.3,790.7,size=54.0
1791296535.368,96.402,mitigate,10.0.0.2,10.0.0.3,meter_100kbps,
1791296536.370,97.404,confirm,10.0.0.1,10.0.0.3,610.6,size=1511.7
1791296536.370,97.405,mitigate,10.0.0.1,10.0.0.3,meter_100kbps,
```

</details>

Folder `dataset/_uji_awal/` berisi uji coba awal sebelum matriks utama. Folder ini tidak
dipakai dalam analisis.

---

## 8. Konfigurasi Parameter

Semua parameter didefinisikan sebagai konstanta di bagian atas `controller/sdn_ddos.py`.

| Kelompok | Parameter | Konstanta | Nilai |
|:---|:---|:---|:---:|
| Polling | Interval tenang / curiga | `POLL_SLOW` / `POLL_FAST` | 5 s / 1 s |
| Tahap 1 | Warmup EWMA | `WARMUP` | 60 s |
| | Faktor EWMA α | `EWMA_ALPHA` | 0,2 |
| | Pengali K | `K_SIGMA` | 3 |
| | σ minimum | `SIGMA_MIN` | 30 pps |
| | Polling berturut-turut untuk alarm | `CONSECUTIVE` | 2 |
| Tahap 2 | Ambang porsi sumber | `SHARE_TH` | 0,5 |
| | Ambang ukuran paket | `SIZE_TH` | 300 byte |
| Mitigasi | Laju meter penyerang | `METER_KBPS` | 100 kbps |
| | Ambang tenang | `CALM_PPS` | 50 pps |
| | Durasi sebelum dilepas | `RELEASE_AFTER` | 30 s |
| Baseline | Polling | `BASE_POLL` | 2 s |
| | Threshold per flow | `BASE_THRESHOLD` | 600 pps |
| | Lama blokir | `BASE_BLOCK_TIME` | 60 s |
| Umum | Idle timeout flow reaktif | `FLOW_IDLE` | 10 s |

---

## 9. Keterbatasan dan Pengembangan

| Keterbatasan | Arah pengembangan |
|:---|:---|
| Topologi kecil (4 switch, 4 host) dengan satu penyerang | Uji pada topologi lebih besar dan serangan terdistribusi |
| Pada serangan terdistribusi, porsi tiap sumber bisa di bawah ambang Tahap 2 | Identifikasi berbasis agregat subnet atau kombinasi fitur |
| Jalur alternatif sudah didefinisikan secara statis | Pemilihan jalur dinamis berdasarkan utilisasi link |
| Parameter (K, ambang porsi, ambang ukuran) diatur manual | Penyetelan otomatis atau analisis sensitivitas |

---

## 10. Penulis dan Kontribusi

<table>
<tr>
<td width="50%" valign="top">

### 👤 Muchammad Basroil Billah
**NIM 26066020003**

**Peran:** Perancang topologi dan lingkungan eksperimen

- 🗺️ Merancang topologi jaringan dua jalur (Path A dan Path B) beserta pengalamatan host
- 🖧 Membangun lingkungan di GNS3 dan GNS3 VM: container Ryu, Open vSwitch, dan host trafik
- ⚙️ Mengonfigurasi switch dan link: OpenFlow 1.3, koneksi controller out-of-band, serta kapasitas, delay, dan antrian via `tc netem`
- 🚀 Menyetel dan mengoptimalkan lingkungan sampai eksperimen berjalan stabil dan hasilnya bisa diulang
- 🤝 Bersama Niken: controller Ryu (`sdn_ddos.py`) dan analisis hasil (`analyze.py`)
- 📝 Menulis setengah draft jurnal

</td>
<td width="50%" valign="top">

### 👤 Niken Febrinikmah Siharta
**NIM 26066020013**

**Peran:** Pengujian dan dokumentasi

- 🧪 Membuat script pengujian: satu run (`run_experiment.sh`), seluruh matriks 95 run (`run_all.sh`), dan pengemasan hasil (`pack_results.sh`)
- 🔍 Membuat script bukti mitigasi (`bukti.sh`) untuk dump flow table dan meter
- 📸 Mendokumentasikan eksperimen: tangkapan layar kanvas GNS3, flow table, dan ringkasan run
- 🤝 Bersama Basroil: controller Ryu (`sdn_ddos.py`) dan analisis hasil (`analyze.py`)
- 📝 Menulis setengah draft jurnal

</td>
</tr>
</table>

### Ringkasan pembagian kerja

| Bagian pekerjaan | Basroil | Niken |
|:---|:---:|:---:|
| Rancangan topologi | ● | |
| Setup GNS3, OVS, Ryu, dan `tc netem` | ● | |
| Optimasi lingkungan eksperimen | ● | |
| Script pengujian (`experiment/`) | | ● |
| Dokumentasi eksperimen | | ● |
| Controller Ryu: deteksi dan mitigasi (`sdn_ddos.py`) | ◐ | ◐ |
| Analisis hasil dan grafik (`analyze.py`) | ◐ | ◐ |
| Draft jurnal | ◐ | ◐ |

<sub>● dikerjakan penuh · ◐ dikerjakan berdua</sub>

<div align="center">
<br>

Magister Teknologi Informasi<br>
Universitas Pembangunan Nasional "Veteran" Jawa Timur

</div>
