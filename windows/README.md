# Jepret untuk Windows

Screenshot + coret, rekam layar + gelembung muka + suara. Satu file `Jepret.exe`, tanpa installer, tanpa upload ke internet.

Butuh Windows 10 versi 2004 atau lebih baru, 64-bit (Intel/AMD). .NET tidak perlu dipasang. Sejauh ini baru diuji di satu laptop Windows 11.

## Pasang

1. Kalau dapatnya `Jepret.zip`, ekstrak dulu (klik kanan → Extract All). Taruh `Jepret.exe` di folder tetap, misalnya `C:\Users\<nama>\Apps\Jepret\`. Jangan dijalankan dari folder Downloads kalau nanti mau dipindah: "Buka saat login" mengingat lokasinya.
2. Klik dua kali. Tidak ada jendela yang terbuka; ikonnya muncul di dekat jam. Kalau tidak kelihatan, klik panah **^** lalu seret ikonnya keluar.
3. Kalau muncul **"Windows protected your PC"**: klik **More info → Run anyway**. Ini karena Jepret belum ditandatangani secara digital. Lakukan hanya kalau file-nya memang dari orang yang Anda percaya.
4. Klik kanan ikon → **Buka saat login** supaya jalan otomatis.

Kalau **Smart App Control** di Windows 11 menyala, aplikasi tanpa tanda tangan bisa diblokir tanpa pilihan "Run anyway".

**Ganti versi:** klik kanan ikon → **Keluar Jepret**, timpa `Jepret.exe`, jalankan lagi.

**Copot:** matikan **Buka saat login**, **Keluar Jepret**, lalu hapus `Jepret.exe`, folder `%APPDATA%\Jepret` (pengaturan), dan `%TEMP%\.net\Jepret`. Rekaman di `Videos\Jepret` tidak ikut terhapus.

## Tombol PrtSc

Di Windows 11, PrtSc biasanya membuka Snipping Tool. Supaya dipakai Jepret: klik kanan ikon → **Atur tombol PrtSc di Windows…**, lalu matikan **Use the Print screen key to open screen capture**. Kalau Lightshot atau aplikasi serupa masih jalan, tutup dulu.

Sebelum itu diatur, pakai tombol cadangan. Panel Jepret selalu menampilkan tombol yang sedang berlaku.

| | Utama | Cadangan |
|---|---|---|
| Screenshot | PrtSc | Ctrl+Alt+9 |
| Rekam layar (mulai / berhenti) | Ctrl+Shift+PrtSc | Ctrl+Alt+Shift+9 |

## Izin Kamera dan Mikrofon

Screenshot dan rekam layar tidak butuh izin. Kamera hanya untuk gelembung muka, mikrofon hanya untuk rekam suara sendiri.

Windows biasanya tidak menampilkan pertanyaan izin untuk aplikasi desktop seperti Jepret, jadi ceknya di Pengaturan:

- **Kamera:** Settings → Privacy & security → **Camera**. Nyalakan **Camera access**, **Let apps access your camera**, dan **Let desktop apps access your camera**. Jalan pintas: Win+R → `ms-settings:privacy-webcam`.
- **Mikrofon:** Settings → Privacy & security → **Microphone**, tiga tombol yang sama. Jalan pintas: Win+R → `ms-settings:privacy-microphone`.

Di Windows 10 letaknya di Settings → Privacy.

| Yang terlihat | Artinya |
|---|---|
| Gelembung: "Izin kamera ditolak" | Klik kanan gelembung → **Pengaturan izin Kamera…** |
| Gelembung: "Kamera tidak ditemukan" | Kamera belum terpasang, atau dimatikan lewat tombol/penutup di laptop |
| Gelembung: "Kamera gagal menyala atau dipakai aplikasi lain" | Tutup Zoom/Meet, lalu tekan C dua kali |
| Notif: "Mikrofon diblokir Windows" | Halaman izinnya terbuka sendiri; nyalakan, lalu rekam lagi |

## Pakai

Klik ikon Jepret → panel kartu: **Screenshot**, **Rekam layar**, **Layar + muka**. Rekam meeting belum ada di Windows.

### Screenshot
Seret untuk memilih area, coret, lalu salin atau simpan.

- Alat: Pilih/geser (V), Pena (P), Garis (L), Panah (A), Kotak (R), Stabilo (M), Teks (T), Sensor (S). Scroll mouse = tebal garis.
- Sensor: tarik kotak di atas data yang mau disamarkan. Tekan S lagi untuk ganti gaya: Blur, Mozaik halus, Kotak solid.
- **Ctrl+C / Enter** salin · **Ctrl+S** simpan PNG · **Ctrl+Z** urungkan · **Esc** batal.

### Rekam layar
Pilih area → atur di bar → **Rekam** (Enter). Berhenti: tekan pintasan rekam lagi, atau klik ikon Jepret yang merah.

- **Suara:** Tanpa, Suara PC, Suara PC + Mikrofon (digabung jadi satu track), atau Mikrofon saja.
- **Kualitas:** Hemat (HEVC) ±9–10 MB/menit, Standar (H.264) ±13–14 MB/menit. Diukur di 1080p 30 fps, tanpa suara, dengan isi yang terus bergerak; layar diam jauh lebih kecil. PC tanpa HEVC otomatis memakai H.264 untuk Hemat.
- **30 / 60 fps:** 60 lebih halus, ±1,5× lebih besar.
- Hasil: `Videos\Jepret\Rekaman Jepret <tanggal> jam <jam>.mp4`. File-nya langsung tersalin (tinggal tempel di chat) dan ditunjukkan di Explorer.
- Hemat tidak terbuka di perangkat penerima? Rekam ulang dengan Standar; H.264 didukung hampir semua pemutar.

### Gelembung muka
Kartu **Layar + muka**, atau tombol kamera / **C** di bar rekam.

- **Seret** = pindah (juga saat merekam). **Klik** = ganti ukuran. **Klik kanan** = pilih ukuran atau buka izin Kamera.
- Gelembungnya ikut terekam karena memang tampil di layar. Bar, bingkai merah, dan panel Jepret tidak ikut terekam.

## Build sendiri

Butuh [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0) (`winget install Microsoft.DotNet.SDK.10`). Dari folder repo:

```powershell
dotnet publish windows/Jepret.Win -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -o windows/publish
```

Hasilnya `windows/publish/Jepret.exe` (±151 MB; dikirim sebagai zip ±60 MB). Saat pertama dibuka, 5 DLL bawaan WPF (±8 MB) diekstrak ke `%TEMP%\.net\Jepret`.

Taruh repo di path yang pendek: compiler WPF bisa melewati file XAML tanpa error kalau path-nya lebih dari 260 karakter. Karena itu, jalankan `--selftest` dan `--panel-snapshot` setelah build.

## Uji

| Perintah | Yang diuji | Hasil |
|---|---|---|
| `Jepret.exe --selftest <out.png>` | Coretan, sensor (dicek OCR), interaksi overlay, gelembung, campur suara | `<out>.txt` + PNG |
| `Jepret.exe --panel-snapshot <out.png>` | Tampilan panel | PNG |
| `Jepret.exe --record-test <out.mp4> <hemat\|standar> <detik> [30\|60] [none\|system\|mic\|systemMic]` | Rekaman nyata, MB/menit | `<out.mp4>.txt` |
| `Jepret.exe --facecam-test <folder>` | Gelembung ikut terekam, bar dan bingkai tidak | `tes-kamera.txt` + PNG |

Kode keluar 0 = lolos, 1 = gagal. `--facecam-test` menyalakan kamera ±10 detik, dan PNG-nya berisi gambar dari kamera: jangan di-commit.
