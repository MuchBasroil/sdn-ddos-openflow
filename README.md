# Adaptive Two-Stage DDoS Detection and Path-Aware Mitigation on SDN

Final project mata kuliah Software Defined Networking (SDN), Magister Teknologi
Informasi UPN "Veteran" Jawa Timur. Repositori ini berisi implementasi controller,
topologi GNS3, script eksperimen, dataset hasil, dan paper.

Topik: deteksi DDoS **lightweight** dua tahap berbasis statistik trafik OpenFlow,
disertai mitigasi **path-aware** (OpenFlow meter pada penyerang plus reroute trafik
korban ke jalur alternatif), tanpa deep packet inspection maupun machine learning.

## Ringkasan Hasil

Dievaluasi pada 5 skenario dan 95 run (5 seed per kondisi).

- Metode usulan mendeteksi seluruh pola serangan (recall 5/5), termasuk SYN flood
  port acak yang gagal dikenali baseline (0/5).
- Throughput trafik sah saat serangan naik dari 4,78 ke 13,26 Mbit/s.
- RTT saat serangan turun dari 101 ke 36,5 ms.
- CPU controller tetap 0,5% pada skenario yang membuat baseline melonjak ke 90,4%.

## Struktur Repositori

```
sdn-final-project/
|-- controller/            # aplikasi Ryu
|   |-- sdn_ddos.py        # metode usulan + baseline (dipilih via env METHOD)
|   `-- fwd_base.py        # forwarding dasar (opsional, untuk uji konektivitas)
|-- gns3-project/          # file proyek GNS3 (.gns3project hasil export)
|-- configuration/         # script konfigurasi switch dan link
|   |-- setup_ovs.sh       # konfigurasi 4 Open vSwitch (dpid, OF1.3, controller)
|   `-- set_links.sh       # pembatasan kapasitas/delay/antrian via tc netem
|-- experiment/            # script menjalankan eksperimen
|   |-- run_experiment.sh  # satu run (controller + trafik + serangan + logging)
|   |-- run_all.sh         # seluruh matriks 95 run
|   |-- pack_results.sh    # mengemas hasil jadi arsip
|   `-- bukti.sh           # dump flow table + meter untuk dokumentasi
|-- dataset/               # log mentah tiap run (events.csv, stats.csv, iperf.json, ...)
|-- results/               # ringkasan agregat
|-- figures/               # gambar untuk paper
|-- paper/                 # paper format IEEE
|-- analyze.py             # agregasi mean + 95% CI, menghasilkan tabel
`-- README.md
```

## Kebutuhan

- GNS3 dengan GNS3 VM (di atas VMware).
- Image Docker di dalam GNS3 VM:
  - Ryu controller (Python 2/3 dengan ryu-manager).
  - Open vSwitch.
  - Host trafik dengan `iperf3`, `hping3`, `ping`, `tcpdump` (image ipterm plus hping3).
- Python 3 di dalam GNS3 VM (untuk ringkasan per run).

## Topologi

Empat Open vSwitch membentuk dua jalur antara sisi client dan sisi server.

- Path A: OVS1 - OVS2 - OVS4, kapasitas 5 Mbit/s, delay 1 ms (bottleneck).
- Path B: OVS1 - OVS3 - OVS4, kapasitas 15 Mbit/s, delay 5 ms (jalur alternatif).
- Host: H1 client sah (10.0.0.1), H2 penyerang (10.0.0.2), H3 korban (10.0.0.3),
  H4 server kedua (10.0.0.4).
- Jaringan manajemen controller dipisah out-of-band (192.168.100.0/24).

## Cara Menjalankan

Seluruh perintah dijalankan di dalam GNS3 VM.

### 1. Siapkan controller

Letakkan `sdn_ddos.py` di dalam container Ryu pada `/root/app/`:

```bash
docker exec -i <container-Ryu> sh -c 'cat > /root/app/sdn_ddos.py' < controller/sdn_ddos.py
```

### 2. Nyalakan semua node di GNS3, lalu konfigurasi switch dan link

```bash
./configuration/setup_ovs.sh
./configuration/set_links.sh
```

Pastikan muncul `OVS1 siap` sampai `OVS4 siap` dan baris tc netem Path A/B.

### 3. Jalankan satu run

```bash
./experiment/run_experiment.sh <RUN_ID> <METHOD> <SCENARIO> [EXTRA_ENV]
# contoh:
./experiment/run_experiment.sh uji proposed S3A
./experiment/run_experiment.sh uji baseline S3C
```

- METHOD: `baseline` atau `proposed`
- SCENARIO: `S1` (normal), `S2` (flash crowd), `S3A` (SYN flood),
  `S3B` (UDP flood), `S3C` (SYN flood port acak)
- EXTRA_ENV (ablation, opsional): `NO_STAGE2=1`, `FIXED_POLL=1`, `NO_REROUTE=1`

Hasil tiap run tersimpan di `~/sdn_results/<RUN_ID>/` dan diringkas otomatis di akhir.

### 4. Jalankan seluruh matriks (95 run)

```bash
nohup ./experiment/run_all.sh > ~/sdn_results/console.log 2>&1 &
tail -f ~/sdn_results/run_all.log
```

Aman diulang: run yang sudah ada otomatis dilewati. Gunakan `SEEDS=1 ./experiment/run_all.sh`
untuk uji cepat 19 run.

### 5. Kemas dan analisis hasil

```bash
./experiment/pack_results.sh           # membuat arsip ~/sdn_results_*.tar.gz
python3 analyze.py                     # tabel mean + 95% CI
```

### 6. Dokumentasi flow table saat serangan

Jalankan satu run di satu terminal, lalu di terminal kedua:

```bash
./experiment/bukti.sh
```

Script menunggu mitigasi aktif lalu menampilkan flow table OVS1 (meter pada
penyerang dan reroute ke Path B) serta meter yang terpasang.

## Parameter Utama

| Parameter | Nilai |
|---|---|
| Polling tenang / sibuk | 5 s / 1 s |
| Warmup EWMA | 60 s |
| alpha ; K | 0,2 ; 3 |
| Ambang porsi ; ukuran paket | 0,5 ; 300 byte |
| Meter penyerang | 100 kbps |
| Ambang tenang ; durasi lepas | 50 pps ; 30 s |
| Baseline polling / threshold / blok | 2 s / 600 pps / 60 s |

## Penulis

- Muchammad Basroil Billah (26066020003)
- Nama Partner Kelompok (NIM)

Magister Teknologi Informasi, UPN "Veteran" Jawa Timur.
