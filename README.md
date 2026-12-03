# Adaptive Two-Stage DDoS Detection and Path-Aware Mitigation Using OpenFlow Traffic Statistics

Implementasi dan evaluasi metode deteksi DDoS **ringan dua tahap** berbasis statistik
trafik OpenFlow, dengan mitigasi **path-aware** (OpenFlow meter pada penyerang dan
reroute trafik korban ke jalur alternatif). Metode ini tidak memakai deep packet
inspection maupun machine learning. Diuji di GNS3 dengan Open vSwitch dan controller Ryu.

Final project mata kuliah Software Defined Networking (SDN), Magister Teknologi Informasi,
UPN "Veteran" Jawa Timur.

![Topologi](figures/fig1_topologi.png)

---

## Daftar Isi

- [Ringkasan Hasil](#ringkasan-hasil)
- [Cara Kerja Metode](#cara-kerja-metode)
- [Topologi](#topologi)
- [Desain Eksperimen](#desain-eksperimen)
- [Hasil Lengkap](#hasil-lengkap)
- [Struktur Repositori](#struktur-repositori)
- [Kebutuhan](#kebutuhan)
- [Cara Menjalankan](#cara-menjalankan)
- [Format Dataset](#format-dataset)
- [Parameter](#parameter)
- [Keterbatasan](#keterbatasan)
- [Penulis](#penulis)

---

## Ringkasan Hasil

Total ada 95 run: 5 skenario, 19 kondisi, dan 5 seed per kondisi.

| | Baseline | Usulan |
|---|---|---|
| Recall deteksi (S3A, S3B, S3C) | 10/15 (gagal pada S3C 0/5) | **15/15** |
| Alarm palsu (S1 normal, S2 flash crowd) | 0/10 | **0/10** |
| Throughput klien sah saat SYN flood (S3A) | 4,78 Mbit/s | **13,26 Mbit/s** (+177,6%) |
| RTT klien sah saat SYN flood (S3A) | 101,4 ms | **36,5 ms** (−64,0%) |
| CPU controller saat SYN flood port acak (S3C) | 90,4% | **0,46%** (−99,5%) |
| Permintaan statistik saat jaringan normal (180 s) | ~92 | **37** (−60%) |

- Metode usulan mendeteksi ketiga pola serangan di semua run. Ini termasuk SYN flood
  dengan port tujuan acak (S3C), yang lolos dari baseline. Pada S3C setiap paket membentuk
  flow baru, sehingga laju per flow tidak pernah melewati threshold, sementara controller
  dibanjiri `packet-in`.
- Reroute ke Path B membuat throughput klien sah hampir tiga kali lipat saat serangan.
- Polling adaptif (5 s saat tenang, 1 s saat curiga) menekan beban permintaan statistik
  saat jaringan normal.

| Throughput saat serangan | RTT saat serangan |
|---|---|
| ![Throughput](figures/throughput_attack.png) | ![RTT](figures/rtt_attack.png) |
| **CPU controller saat serangan** | **Delay deteksi** |
| ![CPU](figures/cpu_attack.png) | ![Delay deteksi](figures/detection_delay.png) |

---

## Cara Kerja Metode

![Alur deteksi](figures/fig2_alur_deteksi.png)

Seluruh logika ada di [`controller/sdn_ddos.py`](controller/sdn_ddos.py). Aplikasi Ryu yang
sama menjalankan baseline maupun metode usulan, dipilih lewat environment variable `METHOD`.

### Baseline (`METHOD=baseline`)

Threshold statis per flow (src, dst, proto, dst port). Statistik di-polling tiap 2 s.
Flow yang melebihi 600 pps membuat sumbernya di-drop selama 60 s.

### Metode usulan (`METHOD=proposed`)

1. **Tahap 1: deteksi anomali per tujuan (EWMA).** Total pps ke setiap server
   dibandingkan dengan threshold adaptif `μ + K·σ`. Nilai μ dan σ dipelajari lewat EWMA
   (α = 0,2) selama warmup 60 s, dengan σ minimum 30 pps. Alarm baru menyala setelah
   2 polling berturut-turut berada di atas threshold.
2. **Tahap 2: identifikasi sumber.** Tahap ini hanya berjalan saat Tahap 1 alarm. Sebuah
   sumber dinyatakan penyerang jika porsinya lebih dari 50% trafik ke korban **dan**
   rata-rata ukuran paketnya di bawah 300 byte. Kalau tidak ada sumber yang memenuhi,
   kenaikan trafik dianggap sah (`benign_shift`, misalnya flash crowd) dan EWMA tetap
   belajar.
3. **Mitigasi path-aware.**
   - Sumber penyerang dibatasi OpenFlow meter 100 kbps di switch ingress (OVS1).
     Penyerang tidak di-drop total.
   - Trafik ke korban dipindahkan dari Path A (bottleneck) ke Path B (alternatif).
4. **Pelepasan.** Mitigasi dilepas jika laju sumber yang dimeter tetap di bawah 50 pps
   selama 30 s. Yang dinilai adalah laju sumber itu, bukan total trafik ke korban, karena
   trafik sah bisa naik setelah reroute.
5. **Polling adaptif.** Interval polling 5 s saat tenang dan 1 s saat ada alarm atau
   mitigasi aktif.

### Varian ablation

| Kode | Env | Perubahan |
|---|---|---|
| `NS` | `NO_STAGE2=1` | Tanpa Tahap 2: sumber dengan pps terbesar langsung dimitigasi |
| `FP` | `FIXED_POLL=1` | Polling tetap 2 s |
| `NR` | `NO_REROUTE=1` | Hanya meter, tanpa reroute ke Path B |

---

## Topologi

Empat Open vSwitch (OpenFlow 1.3) membentuk dua jalur antara sisi klien dan sisi server.

| Jalur | Rute | Kapasitas | Delay |
|---|---|---|---|
| Path A (default, bottleneck) | OVS1 → OVS2 → OVS4 | 5 Mbit/s | 1 ms |
| Path B (alternatif) | OVS1 → OVS3 → OVS4 | 15 Mbit/s | 5 ms |

| Host | IP | Peran |
|---|---|---|
| H1 | 10.0.0.1 | Klien sah (iperf3 + ping ke H3) |
| H2 | 10.0.0.2 | Penyerang / sumber flash crowd |
| H3 | 10.0.0.3 | Server korban |
| H4 | 10.0.0.4 | Server kedua |

Controller terhubung lewat jaringan manajemen out-of-band (192.168.100.0/24). Kapasitas,
delay, dan antrian link diatur dengan `tc netem`.

![Kanvas GNS3](figures/screenshot_gns3_canvas.png)

---

## Desain Eksperimen

Setiap run berlangsung 180 s. Klien sah (H1) menjalankan iperf3 dan ping ke korban (H3)
sepanjang run. Serangan atau beban dari H2 dimulai pada t = 80 s, setelah warmup EWMA
60 s selesai, dan berjalan selama 30 s.

| Skenario | Trafik dari H2 | Tujuan |
|---|---|---|
| S1 | Tidak ada (normal) | Uji alarm palsu |
| S2 | Flash crowd: iperf3 sah | Uji alarm palsu pada lonjakan trafik sah |
| S3A | SYN flood 1 flow (`hping3 -S -p 80`) | Serangan volumetrik TCP |
| S3B | UDP flood (`hping3 -2 -p 53`) | Serangan volumetrik UDP |
| S3C | SYN flood port acak (`hping3 -S -p ++1`) | Serangan yang memecah flow |

Matriksnya:

- S1 dan S2 diuji dengan {B, P}.
- S3A, S3B, dan S3C diuji dengan {B, P, NS, FP, NR}.
- Total (2×2 + 3×5) × 5 seed = **95 run**.

Nama run mengikuti pola `<SKENARIO>_<KODE>_r<seed>`, misalnya `S3A_P_r1`.

---

## Hasil Lengkap

Nilai berikut adalah rata-rata 5 seed. Tabel lengkap dengan SD dan 95% CI ada di
[`results/summary_by_condition.csv`](results/summary_by_condition.csv). Data per run ada di
[`results/per_run.csv`](results/per_run.csv).

### Baseline vs usulan

| Skenario | Metode | Terdeteksi | Delay deteksi (s) | Throughput serangan (Mbit/s) | RTT serangan (ms) | CPU serangan (%) |
|---|---|---|---|---|---|---|
| S1 | Baseline | – (0 alarm) | – | 4,76 | 108,1 | 0,38 |
| S1 | Usulan | – (0 alarm) | – | 4,79 | 112,8 | 0,32 |
| S2 | Baseline | – (0 alarm) | – | 2,54 | 111,9 | 0,38 |
| S2 | Usulan | – (0 alarm) | – | 2,53 | 113,9 | 0,32 |
| S3A | Baseline | 5/5 | 3,42 | 4,78 | 101,4 | 0,42 |
| S3A | Usulan | 5/5 | 4,29 | **13,26** | **36,5** | 0,56 |
| S3B | Baseline | 5/5 | 3,27 | 4,75 | 95,8 | 0,36 |
| S3B | Usulan | 5/5 | 4,45 | **13,28** | **32,7** | 0,46 |
| S3C | Baseline | **0/5** | – | 4,48 | 40,1 | **90,36** |
| S3C | Usulan | 5/5 | 4,14 | **13,63** | **34,4** | **0,46** |

Delay deteksi metode usulan sekitar 1 s lebih lambat dari baseline. Ini konsekuensi dari
syarat 2 polling berturut-turut dan polling tenang 5 s. Sebagai gantinya, metode usulan
tidak menghasilkan alarm palsu, mendeteksi S3C, dan mempertahankan kualitas layanan klien sah.

### Ablation (S3A / S3B / S3C)

| Varian | Throughput serangan (Mbit/s) | RTT serangan (ms) | Delay deteksi (s) | Permintaan statistik / run |
|---|---|---|---|---|
| Usulan penuh (P) | 13,26 / 13,28 / 13,63 | 36,5 / 32,7 / 34,4 | 4,29 / 4,45 / 4,14 | ~85 |
| Tanpa Tahap 2 (NS) | 1,09 / 1,15 / 1,19 | 21,9 / 16,9 / 17,0 | 4,19 / 4,49 / 4,46 | ~83 |
| Polling tetap (FP) | 13,58 / 13,78 / 13,68 | 35,7 / 33,6 / 35,1 | 3,60 / 3,85 / 3,55 | ~93 |
| Tanpa reroute (NR) | 4,66 / 4,66 / 4,66 | 72,0 / 59,6 / 64,5 | 5,19 / 4,54 / 4,21 | ~83 |

- **Tahap 2 penting untuk melindungi klien sah.** Tanpa Tahap 2, setelah penyerang
  dimeter, klien sah (H1) menjadi sumber pps terbesar lalu ikut dimeter. Akibatnya
  throughput-nya jatuh ke sekitar 1,1 Mbit/s. Contohnya bisa dilihat di
  `dataset/S3A_NS_r1/events.csv`.
- **Reroute adalah sumber utama kenaikan throughput.** Dengan meter saja, throughput tetap
  tertahan kapasitas Path A (sekitar 4,7 Mbit/s).
- **Polling tetap memberi deteksi sedikit lebih cepat** dengan biaya lebih banyak permintaan
  statistik. Selisih terbesar terlihat saat jaringan normal: 37 permintaan pada usulan
  dibanding sekitar 92 pada polling 2 s.

---

## Struktur Repositori

```
.
├── analyze.py              # agregasi dataset → results/*.csv + figures/*.png
├── controller/
│   ├── sdn_ddos.py         # aplikasi Ryu: baseline + metode usulan + ablation
│   └── fwd_base.py         # forwarding dasar (uji konektivitas)
├── configuration/          # script konfigurasi OVS dan tc netem (lihat catatan)
├── experiment/
│   ├── run_experiment.sh   # satu run: controller + trafik + serangan + logging
│   ├── run_all.sh          # seluruh matriks 95 run (aman diulang)
│   ├── pack_results.sh     # mengemas hasil jadi arsip .tar.gz
│   └── bukti.sh            # dump flow table + meter saat mitigasi aktif
├── dataset/                # log mentah 95 run + uji coba awal (_uji_awal/)
├── results/                # per_run.csv, summary_by_condition.csv, improvement.csv
├── figures/                # grafik hasil, diagram, dan dokumentasi
├── gns3-project/           # file proyek GNS3 (lihat catatan)
└── paper/                  # paper format IEEE (.pdf dan .docx)
```

> **Catatan:** `configuration/setup_ovs.sh`, `configuration/set_links.sh`, dan file
> proyek GNS3 belum disertakan. Folder tersebut saat ini hanya berisi placeholder.

Paper lengkap: [`paper/Paper_SDN_DDoS_IEEE_final.pdf`](paper/Paper_SDN_DDoS_IEEE_final.pdf)

---

## Kebutuhan

**Eksperimen**

- GNS3 dengan GNS3 VM (diuji di atas VMware).
- Image Docker di dalam GNS3 VM:
  - Controller Ryu (`ryu-manager`).
  - Open vSwitch.
  - Host dengan `iperf3`, `hping3`, `ping`, dan `tcpdump` (image ipterm ditambah hping3).
- Python 3 di GNS3 VM, untuk ringkasan per run.

**Analisis**

- Python 3.
- `matplotlib`, hanya untuk membuat grafik. Tabel CSV tetap dibuat tanpa matplotlib.

---

## Cara Menjalankan

Langkah 1–4 dan 6 dijalankan di dalam GNS3 VM.

### 1. Pasang controller

```bash
docker exec -i <container-Ryu> sh -c 'cat > /root/app/sdn_ddos.py' < controller/sdn_ddos.py
```

### 2. Nyalakan semua node di GNS3, lalu konfigurasi switch dan link

```bash
./configuration/setup_ovs.sh   # dpid, OpenFlow 1.3, alamat controller untuk OVS1–OVS4
./configuration/set_links.sh   # kapasitas, delay, dan antrian Path A/B via tc netem
```

Pastikan muncul `OVS1 siap` sampai `OVS4 siap` dan baris konfigurasi tc netem Path A/B.

### 3. Jalankan satu run

```bash
./experiment/run_experiment.sh <RUN_ID> <METHOD> <SCENARIO> [EXTRA_ENV]

# contoh
./experiment/run_experiment.sh uji proposed S3A
./experiment/run_experiment.sh uji baseline S3C
./experiment/run_experiment.sh uji proposed S3A NO_REROUTE=1
```

| Argumen | Nilai |
|---|---|
| `METHOD` | `baseline`, `proposed` |
| `SCENARIO` | `S1`, `S2`, `S3A`, `S3B`, `S3C` |
| `EXTRA_ENV` (opsional) | `NO_STAGE2=1`, `FIXED_POLL=1`, `NO_REROUTE=1` |

Hasil tersimpan di `~/sdn_results/<RUN_ID>/`, dengan ringkasan otomatis di `summary.txt`.

### 4. Jalankan seluruh matriks (95 run, sekitar 5,5 jam)

```bash
./experiment/run_all.sh --list          # lihat daftar run tanpa menjalankan
nohup ./experiment/run_all.sh > ~/sdn_results/console.log 2>&1 &
tail -f ~/sdn_results/run_all.log
```

Script ini aman diulang. Run yang sudah punya `events.csv` dilewati, dan run yang gagal
dicoba ulang sekali. Untuk uji cepat, pakai `SEEDS=1 ./experiment/run_all.sh` (19 run).

### 5. Analisis

```bash
./experiment/pack_results.sh            # (di GNS3 VM) arsip ~/sdn_results_*.tar.gz
python3 analyze.py                      # dari root repositori
python3 analyze.py --data dataset --out results --fig figures
```

### 6. Dokumentasi flow table saat serangan

Jalankan satu run di terminal pertama, lalu jalankan ini di terminal kedua:

```bash
./experiment/bukti.sh
```

Script menunggu sampai mitigasi aktif. Setelah itu script menampilkan flow table OVS1
(meter pada penyerang dan reroute ke Path B) serta meter yang terpasang.

![Flow table saat mitigasi](figures/doc_flowtable.png)

---

## Format Dataset

Setiap folder `dataset/<RUN_ID>/` berisi:

| File | Isi |
|---|---|
| `meta.txt` | Metode, skenario, env ablation, waktu mulai dan serangan, IP host |
| `events.csv` | Kejadian controller: `alarm`, `confirm`, `mitigate`, `release`, `benign_shift`, `poll_interval` (usulan), `drop` (baseline) |
| `stats.csv` | Statistik tiap polling: pps per tujuan dan per sumber, μ, σ, threshold, alarm, interval, CPU, jumlah permintaan statistik |
| `iperf.json` | Output iperf3 H1 → H3 per detik |
| `ping.log` | RTT H1 → H3 |
| `cpu_host.csv` | CPU container controller |
| `attack.log` | Statistik akhir hping3 / iperf3 dari H2 |
| `ryu.log` | Log ryu-manager |
| `summary.txt` | Ringkasan run: fase pra / serangan / pasca |

Metrik dibagi menjadi tiga fase: **pra** (sebelum t = 80 s), **serangan** (t = 80–110 s),
dan **pasca** (setelah t = 110 s).

`dataset/_uji_awal/` berisi uji coba awal sebelum matriks utama. Folder ini tidak dipakai
dalam analisis.

---

## Parameter

| Parameter | Nilai |
|---|---|
| Polling tenang / sibuk | 5 s / 1 s |
| Warmup EWMA | 60 s |
| α ; K ; σ minimum | 0,2 ; 3 ; 30 pps |
| Polling berturut-turut untuk alarm | 2 |
| Ambang porsi sumber ; ukuran paket | 0,5 ; 300 byte |
| Meter penyerang | 100 kbps |
| Ambang tenang ; durasi pelepasan | 50 pps ; 30 s |
| Baseline: polling / threshold / blok | 2 s / 600 pps per flow / 60 s |
| Idle timeout flow reaktif | 10 s |

---

## Keterbatasan

- Topologi kecil (4 switch, 4 host) dengan satu penyerang. Serangan terdistribusi dengan
  banyak sumber kecil belum diuji. Pada kasus itu, porsi tiap sumber bisa berada di bawah
  ambang Tahap 2.
- Jalur alternatif sudah didefinisikan secara statis. Pemilihan jalur dinamis belum
  diimplementasikan.
- Parameter (K, ambang porsi, ambang ukuran paket) ditetapkan secara manual untuk topologi
  ini.

---

## Penulis

- Muchammad Basroil Billah (26066020003)
- Niken Febrinikmah Siharta (26066020013)

Magister Teknologi Informasi, UPN "Veteran" Jawa Timur.
