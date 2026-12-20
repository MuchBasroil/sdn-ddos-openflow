# Lightweight Two-Stage DDoS Detection and Path-Aware Mitigation Using OpenFlow Traffic Statistics in SDN

Final project mata kuliah Infrastruktur Teknologi & Informasi, Magister Teknologi Informasi,
UPN "Veteran" Jawa Timur.

Muchammad Basroil Billah, Niken Febrinikmah Siharta

Paper: [PDF](paper/Paper_SDN_DDoS_IEEE_final.pdf) · [DOCX](paper/Paper_SDN_DDoS_IEEE_final.docx)<br>
Proposal: [PDF](proposal/MTI_ITI_Proposal_Penelitian_26066020003_Muchammad_Basroil_Billah.pdf) · [DOCX](proposal/MTI_ITI_Proposal_Penelitian_26066020003_Muchammad_Basroil_Billah.docx)<br>
Presentasi: [PPTX](presentasi/Presentasi_ETS_DDoS_SDN.pptx)<br>
Video demo: [YouTube](https://www.youtube.com/watch?v=eYCqYrKan8o)

## Ringkasan

Repositori ini berisi implementasi dan data eksperimen untuk metode deteksi DDoS di SDN yang
hanya memakai statistik flow OpenFlow, tanpa deep packet inspection maupun machine learning.
Deteksi dilakukan dalam dua tahap. Tahap pertama memantau total trafik ke setiap tujuan dengan
threshold adaptif berbasis EWMA. Tahap kedua menentukan sumber penyerang dari porsi trafik dan
ukuran paketnya. Penyerang kemudian dibatasi dengan OpenFlow meter, dan trafik ke korban
dipindahkan ke jalur alternatif.

Metode ini diuji di GNS3 (4 Open vSwitch, controller Ryu) dalam 5 skenario dan 95 run, lalu
dibandingkan dengan baseline threshold statis per flow. Hasilnya:

- Ketiga jenis serangan terdeteksi di semua run, termasuk SYN flood dengan port acak yang
  sama sekali tidak terdeteksi oleh baseline (0/5).
- Tidak ada alarm palsu pada trafik normal maupun flash crowd.
- Saat SYN flood, throughput klien sah naik dari 4,78 menjadi 13,26 Mbit/s dan RTT turun dari
  101,4 menjadi 36,5 ms.
- Saat SYN flood port acak, CPU controller tetap 0,46%, sedangkan baseline mencapai 90,36%.

## Topologi

![Topologi di GNS3](figures/screenshot_gns3_canvas.png)

Topologi di GNS3 terdiri dari controller Ryu, switch manajemen (MGMT), empat Open vSwitch,
dan empat host. Semua node berjalan sebagai container Docker.

- Path A: OVS1 – OVS2 – OVS4, 5 Mbit/s, delay 1 ms. Jalur default sekaligus bottleneck.
- Path B: OVS1 – OVS3 – OVS4, 15 Mbit/s, delay 5 ms. Jalur alternatif untuk reroute.
- Host: H1 klien sah (10.0.0.1), H2 penyerang (10.0.0.2), H3 korban (10.0.0.3), H4 server
  kedua (10.0.0.4).
- Controller terhubung lewat jaringan manajemen out-of-band (192.168.100.0/24).
- Kapasitas, delay, dan antrian link diatur dengan `tc netem`.

## Metode

![Alur deteksi](figures/fig2_alur_deteksi.png)

Baseline dan metode usulan ada dalam satu aplikasi Ryu,
[`controller/sdn_ddos.py`](controller/sdn_ddos.py), dan dipilih lewat environment variable
`METHOD`.

**Baseline.** Statistik di-polling setiap 2 s. Flow (src, dst, proto, dst port) yang melebihi
600 pps membuat sumbernya di-drop selama 60 s.

**Tahap 1.** Total pps ke setiap tujuan dibandingkan dengan threshold μ + 3σ. Nilai μ dan σ
dihitung dengan EWMA (α = 0,2). Selama 60 s pertama (warmup), EWMA hanya belajar dan alarm
belum bisa menyala. Setelah itu, alarm menyala jika threshold terlewati dua kali polling
berturut-turut.

**Tahap 2.** Tahap ini hanya berjalan saat ada alarm. Sumber dianggap penyerang jika porsinya
lebih dari 50% trafik ke korban dan rata-rata ukuran paketnya di bawah 300 byte. Jika tidak
ada sumber yang memenuhi syarat itu, kenaikan trafik dianggap sah, misalnya flash crowd.

**Mitigasi.** Penyerang dibatasi meter 100 kbps di OVS1, dan rute ke korban dipindahkan ke
Path B. Mitigasi dilepas setelah laju penyerang berada di bawah 50 pps selama 30 s. Saat
dilepas, meter dihapus dan rute ke korban dikembalikan ke Path A.

**Polling adaptif.** Interval polling 5 s saat jaringan tenang dan 1 s saat ada alarm atau
mitigasi aktif.

Untuk ablation, tiga komponen bisa dimatikan: `NO_STAGE2=1` menghilangkan Tahap 2,
`FIXED_POLL=1` membuat polling tetap 2 s, dan `NO_REROUTE=1` membuat mitigasi hanya
memakai meter.

## Eksperimen

| Skenario | Trafik dari H2 |
|---|---|
| S1 | Tidak ada (normal) |
| S2 | Flash crowd, iperf3 sah |
| S3A | SYN flood satu flow (`hping3 -S -p 80`) |
| S3B | UDP flood (`hping3 -2 -p 53`) |
| S3C | SYN flood port acak (`hping3 -S -p ++1`) |

Setiap run berdurasi 180 s. H1 mengirim iperf3 dan ping ke H3 sepanjang run. Serangan
dimulai pada t = 80 s dan berlangsung 30 s.

S1 dan S2 diuji dengan baseline (B) dan usulan (P). S3A–S3C diuji dengan B, P, dan tiga
varian ablation (NS, FP, NR). Setiap kondisi diulang 5 kali, sehingga totalnya 95 run. Nama
run mengikuti pola `<skenario>_<varian>_r<seed>`, misalnya `S3A_P_r1`.

## Hasil

Nilai di bawah adalah rata-rata 5 run. Throughput, RTT, dan CPU diukur selama serangan
berlangsung (t = 80–110 s). SD dan 95% CI ada di
[`results/summary_by_condition.csv`](results/summary_by_condition.csv).

| Skenario | Metode | Terdeteksi | Delay (s) | Throughput (Mbit/s) | RTT (ms) | CPU (%) |
|---|---|---|---|---|---|---|
| S1 | Baseline | tidak ada alarm | – | 4,76 | 108,1 | 0,38 |
| S1 | Usulan | tidak ada alarm | – | 4,79 | 112,8 | 0,32 |
| S2 | Baseline | tidak ada alarm | – | 2,54 | 111,9 | 0,38 |
| S2 | Usulan | tidak ada alarm | – | 2,53 | 113,9 | 0,32 |
| S3A | Baseline | 5/5 | 3,42 | 4,78 | 101,4 | 0,42 |
| S3A | Usulan | 5/5 | 4,29 | 13,26 | 36,5 | 0,56 |
| S3B | Baseline | 5/5 | 3,27 | 4,75 | 95,8 | 0,36 |
| S3B | Usulan | 5/5 | 4,45 | 13,28 | 32,7 | 0,46 |
| S3C | Baseline | 0/5 | – | 4,48 | 40,1 | 90,36 |
| S3C | Usulan | 5/5 | 4,14 | 13,63 | 34,4 | 0,46 |

| | |
|---|---|
| ![Throughput](figures/throughput_attack.png) | ![RTT](figures/rtt_attack.png) |
| ![CPU](figures/cpu_attack.png) | ![Delay deteksi](figures/detection_delay.png) |

Baseline gagal pada S3C karena flow baseline dibedakan per port tujuan. Setiap paket dengan
port acak membentuk flow baru, sehingga laju per flow tidak pernah melewati 600 pps, dan
setiap flow baru memicu `packet-in` ke controller. Metode usulan memasang flow per pasangan
sumber dan tujuan, lalu menjumlahkan trafik per tujuan. Karena itu, pola ini tetap terdeteksi
dan controller tidak dibanjiri `packet-in`. Sebagai gantinya, deteksi metode usulan sekitar 1 s lebih lambat karena syarat
dua polling berturut-turut.

### Persentase perubahan metode usulan terhadap baseline

Dihitung dari rata-rata 5 run selama serangan, (usulan − baseline) / baseline. Sumber:
[`results/improvement.csv`](results/improvement.csv). Untuk throughput, nilai positif berarti
lebih baik. Untuk RTT, CPU, dan delay, nilai negatif berarti lebih baik.

| Skenario | Throughput | RTT | CPU controller | Delay deteksi |
|---|---|---|---|---|
| S1 | +0,6% | +4,4% | −15,8% | – |
| S2 | −0,6% | +1,8% | −15,8% | – |
| S3A | **+177,6%** | **−64,0%** | +33,3% | +25,4% |
| S3B | **+179,4%** | **−65,9%** | +27,8% | +36,1% |
| S3C | **+204,3%** | −14,2% | **−99,5%** | baseline tidak mendeteksi |

Jumlah permintaan statistik per run turun 59,8% saat jaringan normal (37 dibanding 92), tetapi
hanya 7,6% pada S3C (85 dibanding 92), karena polling menjadi 1 s selama mitigasi aktif.

### Kondisi saat metode usulan tidak unggul

- **Deteksi lebih lambat pada serangan yang mudah.** Pada S3A dan S3B, baseline mendeteksi
  25–36% lebih cepat (3,42 ± 0,76 s dibanding 4,29 ± 1,42 s, dan 3,27 ± 0,96 s dibanding
  4,45 ± 0,58 s). Penyebabnya, Tahap 1 menunggu dua polling berturut-turut di atas threshold,
  dan interval polling saat tenang adalah 5 s. Varian polling tetap (FP) memangkas selisih
  ini sekitar 0,6–0,7 s, dengan biaya permintaan statistik yang lebih banyak.
- **CPU sedikit lebih tinggi pada S3A dan S3B.** CPU naik 28–33% dibanding baseline karena
  Tahap 2, pemasangan meter, reroute, dan polling 1 s. Nilai absolutnya tetap kecil (0,46–0,56%
  dibanding 0,36–0,42%).
- **Tidak ada keuntungan saat flash crowd (S2).** Throughput H1 turun ke sekitar 2,5 Mbit/s
  pada kedua metode. Metode usulan dengan benar tidak memitigasi trafik sah, tetapi juga tidak
  memindahkan rute, sehingga Path B yang lebih lega tidak dimanfaatkan.
- **RTT dan loss pada S1 tidak lebih baik.** RTT rata-rata 4,4% lebih tinggi, tetapi angka
  ini ditarik oleh satu run (`S1_P_r1`, 130,9 ms). Empat run lainnya 107,5–108,9 ms, sama
  dengan baseline. Loss 2,0% dibanding 0,33% setara dengan selisih sekitar satu ping dari 60,
  dan masih berada dalam rentang SD (±0,75 dan ±1,39). Jadi tidak ada perbedaan yang berarti
  saat jaringan normal.
- **Peningkatan RTT pada S3C kecil (−14,2%).** RTT baseline pada S3C sudah rendah (40,1 ms),
  jauh di bawah S3A dan S3B, sehingga ruang perbaikannya sempit.
- **Bergantung pada Tahap 2.** Tanpa Tahap 2, klien sah ikut dibatasi dan throughput-nya
  jatuh ke sekitar 1,1 Mbit/s (lihat Ablation). Pada serangan terdistribusi dengan banyak
  sumber kecil, porsi tiap sumber bisa di bawah ambang 50%, sehingga Tahap 2 berisiko tidak
  menemukan penyerang. Kondisi ini belum diuji (lihat Keterbatasan).

### Ablation

Nilai ditulis untuk S3A / S3B / S3C.

| Varian | Throughput (Mbit/s) | RTT (ms) | Delay (s) |
|---|---|---|---|
| Usulan (P) | 13,26 / 13,28 / 13,63 | 36,5 / 32,7 / 34,4 | 4,29 / 4,45 / 4,14 |
| Tanpa Tahap 2 (NS) | 1,09 / 1,15 / 1,19 | 21,9 / 16,9 / 17,0 | 4,19 / 4,49 / 4,46 |
| Polling tetap (FP) | 13,58 / 13,78 / 13,68 | 35,7 / 33,6 / 35,1 | 3,60 / 3,85 / 3,55 |
| Tanpa reroute (NR) | 4,66 / 4,66 / 4,66 | 72,0 / 59,6 / 64,5 | 5,19 / 4,54 / 4,21 |

- **Reroute** adalah penyumbang terbesar kenaikan throughput. Tanpa reroute, throughput
  tertahan di kapasitas Path A.
- **Tanpa Tahap 2**, klien sah ikut kena meter. Setelah penyerang dibatasi, H1 menjadi sumber
  dengan pps terbesar, sehingga throughput-nya jatuh ke sekitar 1,1 Mbit/s. Contohnya ada di
  `dataset/S3A_NS_r1/events.csv`.
- **Polling tetap 2 s** mendeteksi sekitar 0,6–0,7 s lebih cepat, tetapi lebih boros. Saat
  jaringan normal, polling 2 s (yang dipakai baseline) menghasilkan sekitar 92 permintaan
  statistik per run, sedangkan polling adaptif hanya 37.

## Menjalankan Eksperimen

Kebutuhan:

- GNS3 dan GNS3 VM.
- Image Docker `osrg/ryu`, `gns3/openvswitch`, dan `ipterm-hping` (ipterm yang ditambah
  `hping3`). Image `ipterm-hping` dibuat di GNS3 VM dari `docker/Dockerfile` dengan
  `docker build -t ipterm-hping:latest docker/`.
- Akses `sudo` di GNS3 VM, karena `set_links.sh` memakai `sudo nsenter`.
- Python 3. `matplotlib` hanya diperlukan untuk membuat grafik.

Buka `gns3-project/sdn-ddos.gns3` di GNS3 lewat File → Open project, lalu nyalakan semua
node. File ini hanya berisi topologi, jadi image Docker di atas harus sudah tersedia di
GNS3 VM. Perintah berikut dijalankan di GNS3 VM:

```bash
git clone https://github.com/MuchBasroil/sdn-ddos-openflow.git
cd sdn-ddos-openflow

# salin controller ke container Ryu
RYU=$(docker ps --format '{{.Names}}' | grep '^GNS3\.Ryu\.')
docker exec -i "$RYU" sh -c 'cat > /root/app/sdn_ddos.py' < controller/sdn_ddos.py

# konfigurasi switch dan link
./configuration/setup_ovs.sh
./configuration/set_links.sh

# satu run: <run_id> <baseline|proposed> <S1|S2|S3A|S3B|S3C> [NO_STAGE2=1|FIXED_POLL=1|NO_REROUTE=1]
./experiment/run_experiment.sh uji proposed S3A

# seluruh 95 run (sekitar 5,5 jam); run yang sudah selesai akan dilewati
mkdir -p ~/sdn_results
nohup ./experiment/run_all.sh > ~/sdn_results/console.log 2>&1 &
```

Hasil setiap run tersimpan di `~/sdn_results/<run_id>/`. Gunakan `pack_results.sh` untuk
mengemas semua hasil. Untuk melihat flow table dan meter saat mitigasi aktif, jalankan
`bukti.sh` di terminal kedua selama sebuah run berjalan.

Untuk merekam bukti yang lebih lengkap dalam satu run (capture paket untuk Wireshark, memori
controller, dan flow table sebelum, saat, dan sesudah serangan), jalankan:

```bash
bash experiment/bukti_lengkap.sh --siapkan   # pasang controller, OVS, netem
bash experiment/bukti_lengkap.sh             # S3A metode usulan, sekitar 4 menit
```

Contoh hasilnya ada di [`dataset/_bukti_tambahan/`](dataset/_bukti_tambahan/). Run ini bukan
bagian dari 95 run.

Tabel dan grafik di `results/` dan `figures/` dibuat dengan:

```bash
python3 analyze.py --data dataset --out results --fig figures
```

> Catatan: `configuration/setup_ovs.sh` dan `configuration/set_links.sh` disusun ulang setelah
> eksperimen selesai karena script aslinya tidak tersimpan. Isinya mengikuti topologi di
> `controller/sdn_ddos.py` dan `gns3-project/sdn-ddos.gns3`, dan sudah diuji ulang pada
> 4 Desember 2026. Run uji S1 dan S3A dengan kedua script ini menghasilkan throughput, RTT,
> dan jumlah stats request yang setara dengan dataset. `set_links.sh` menjalankan `tc` dari
> GNS3 VM lewat `sudo nsenter`, karena image Open vSwitch tidak memuat `tc`.

## Isi Repositori

```
controller/     aplikasi Ryu (sdn_ddos.py) dan forwarding dasar (fwd_base.py)
configuration/  script konfigurasi OVS dan tc netem
docker/         Dockerfile image host ipterm-hping
experiment/     run_experiment.sh, run_all.sh, pack_results.sh, bukti.sh, bukti_lengkap.sh
gns3-project/   topologi GNS3
dataset/        log mentah 95 run, uji coba awal di _uji_awal/, dan bukti tambahan
                (pcap, memori, flow table) di _bukti_tambahan/
results/        per_run.csv, summary_by_condition.csv, improvement.csv
figures/        grafik dan gambar untuk paper
paper/          paper format IEEE
proposal/       proposal penelitian
presentasi/     slide presentasi ETS
analyze.py      pengolah dataset menjadi tabel dan grafik
```

Setiap folder run di `dataset/` berisi:

- `meta.txt`: metadata run.
- `events.csv`: kejadian controller (alarm, konfirmasi, mitigasi, pelepasan).
- `stats.csv`: statistik setiap polling.
- `iperf.json` dan `ping.log`: trafik klien sah.
- `cpu_host.csv`: penggunaan CPU controller.
- `attack.log` (S3) atau `flash.log` (S2): output hping3 atau iperf3 dari H2. S1 tidak
  punya file ini.
- `ryu.log`: log controller.
- `summary.txt`: ringkasan per fase.

## Keterbatasan

Pengujian hanya memakai satu penyerang pada topologi kecil. Pada serangan terdistribusi,
porsi tiap sumber bisa berada di bawah ambang Tahap 2. Jalur alternatif ditentukan secara
statis, dan parameter seperti K, ambang porsi, dan ambang ukuran paket diatur manual untuk
topologi ini.

## Kontribusi

| Pekerjaan | Basroil | Niken |
|---|---|---|
| Perancangan proposal | ✓ | ✓ |
| Rancangan topologi | ✓ | |
| Setup dan optimasi lingkungan (GNS3, OVS, Ryu, tc netem) | ✓ | |
| Script pengujian (`experiment/`) | | ✓ |
| Dokumentasi eksperimen | | ✓ |
| Controller (`sdn_ddos.py`) | ✓ | ✓ |
| Analisis hasil (`analyze.py`) | ✓ | ✓ |
| Draft jurnal | ✓ | ✓ |

- Muchammad Basroil Billah, 26066020003
- Niken Febrinikmah Siharta, 26066020013
