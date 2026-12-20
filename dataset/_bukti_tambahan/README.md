# Bukti tambahan: capture paket, memori, dan flow table

Folder ini berisi satu run tambahan **S3A dengan metode usulan** (`bukti_S3A_P`) yang direkam
dengan `experiment/bukti_lengkap.sh` pada 21 Desember 2026. Run ini melengkapi data yang tidak
direkam saat 95 run utama: capture paket untuk Wireshark, penggunaan memori controller, dan
flow table OVS pada tiga fase.

> Run ini **bukan bagian dari 95 run** dan tidak dipakai di `results/` maupun di paper.
> Perekaman paket menambah beban pada GNS3 VM, jadi angkanya tidak untuk dibandingkan
> langsung dengan dataset utama.

## Isi

| File | Isi |
|---|---|
| `capture/H2_penyerang.pcap` | Trafik di eth0 H2 (penyerang), 27.214 paket |
| `capture/H3_korban.pcap` | Trafik di eth0 H3 (korban), 198.879 paket |
| `capture/Ryu_openflow.pcap` | Kanal OpenFlow controller (TCP 6653), 996 paket |
| `memory.csv` | Tiap 1 s: RSS `ryu-manager` dan memori terpakai GNS3 VM (MB) |
| `flowtable/1_sebelum_serangan.txt` | `dump-flows` dan `dump-ports` OVS1–OVS4, meter OVS1, t = 65 s |
| `flowtable/2_saat_serangan.txt` | Sama, t = 84 s (mitigasi aktif) |
| `flowtable/3_setelah_serangan.txt` | Sama, t = 172 s (mitigasi sudah dilepas) |
| `run/` | Log run dengan format yang sama seperti folder lain di `dataset/` |
| `console.log`, `pemeriksaan.txt` | Output script dan hasil pemeriksaan otomatis |

Capture hanya menyimpan 128 byte pertama tiap paket (header saja). Jumlah paket diambil dari
log tcpdump di `capture/*.log`, tanpa paket yang di-drop oleh kernel.

## Ringkasan hasil

Dari `run/summary.txt` dan `run/events.csv`:

- Alarm, konfirmasi penyerang (10.0.0.2, ukuran paket 54 byte), meter, dan reroute terjadi
  **4,1 s** setelah serangan mulai. Mitigasi dilepas pada detik ke-62. Tidak ada alarm palsu
  sebelum serangan.
- Throughput H1 → H3: 4,77 (sebelum), 13,07 (saat serangan), 9,06 Mbit/s (sesudah).
- RTT H1 → H3: 106,3 / 36,0 / 73,9 ms.
- CPU `ryu-manager`: 0,3 / 0,6 / 0,5 %.

Dari `memory.csv`:

- RSS `ryu-manager` stabil **38,4–38,5 MB** sepanjang run, termasuk saat serangan.
- Memori terpakai GNS3 VM 910–1005 MB dari 7.936 MB.

Dari `flowtable/` (OVS1, switch ingress):

| Fase | Flow 10.0.0.2 → 10.0.0.3 | Rute ke 10.0.0.3 | Meter |
|---|---|---|---|
| Sebelum serangan | belum ada | `output:4` (Path A) | tidak ada |
| Saat serangan | `actions=meter:102,output:5` | `output:5` (Path B) | `meter=102`, drop 100 kbps |
| Setelah serangan | dihapus | `output:4` (Path A) | tidak ada |

## Membuka capture di Wireshark

| File | Filter |
|---|---|
| `H2_penyerang.pcap` | `tcp.flags.syn == 1 && tcp.flags.ack == 0` |
| `H3_korban.pcap` | `ip.src == 10.0.0.2` |
| `Ryu_openflow.pcap` | `openflow_v4` |

Grafik laju serangan dapat dilihat lewat Statistics → I/O Graphs.

## Mengulang perekaman

Di GNS3 VM, dari root repo, setelah semua node di-Start:

```bash
bash experiment/bukti_lengkap.sh --siapkan   # pasang controller, OVS, netem
bash experiment/bukti_lengkap.sh             # S3A metode usulan, sekitar 4 menit
bash experiment/bukti_lengkap.sh S3C baseline   # skenario/metode lain (opsional)
```

Hasil tersimpan di `~/sdn_bukti/bukti_<skenario>_<B|P>/` beserta arsip `.tar.gz`. Script ini
butuh `tcpdump` di GNS3 VM dan akses `sudo` tanpa password.
