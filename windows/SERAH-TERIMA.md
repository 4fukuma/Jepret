# Jepret untuk Windows — serah terima dari sesi Mac (23 Des 2026)

Dokumen ini melanjutkan sesi Claude di Mac. Baca juga `windows/CLAUDE.md` (aturan kerja).
Versi Mac ada di `Sources/Jepret/` (Swift/AppKit). Pakai sebagai **acuan perilaku dan teks**, jangan diubah.

## Tujuan
App Windows setara Jepret Mac versi **inti Loom**: screenshot + coret, rekam layar + gelembung muka + suara.
Pemakai: owner dan Mas Tri (pembanding: Loom Business $18/bulan). Janji ke pemakai: "Hasil rekamannya lebih ringan size-nya, kualitasnya tetap HD".

## Lingkup v1 (wajib)
1. **Ikon di system tray + panel kartu.** Klik kiri ikon → panel gelap berisi 4 kartu 2×2. Klik kanan → menu Pengaturan + Keluar.
   - Screenshot (biru) · Rekam layar (merah) · Layar + muka (ungu, label "Baru") · Rekam meeting (oranye, nonaktif: "Segera").
   - Tombol Folder rekaman. Esc atau klik di luar → panel tertutup.
   - Saat merekam, kartu Rekam layar berubah jadi "Berhenti rekam" + timer.
   - Acuan tampilan: `windows/referensi/panel-mac.png` dan `Sources/Jepret/ControlPanel.swift` (warna, teks, ukuran).
2. **Screenshot.** Overlay di semua monitor → seret untuk memilih area → toolbar di bawah area:
   - Alat: Pilih/geser, Pena, Garis, Panah, Kotak, Stabilo, Teks, Sensor (blur / mozaik / kotak solid).
   - 6 warna, tebal garis lewat scroll.
   - Aksi: Urungkan (Ctrl+Z), Salin (Ctrl+C / Enter), Simpan PNG (Ctrl+S), Batal (Esc).
   - Acuan: `OverlayView.swift`, `Toolbar.swift`, `Annotation.swift`, `Sensor.swift`.
   - Sensor otomatis (OCR, `Windows.Media.Ocr`) boleh menyusul di v1.1.
3. **Rekam layar.** Pilih area → bar rekam berisi:
   - Suara: Tanpa / Suara PC / Suara PC + Mikrofon / Mikrofon saja.
   - Kualitas: Hemat (HEVC bila encoder ada, selain itu H.264 bitrate rendah) / Standar (H.264).
   - 30/60 fps, tombol **kamera** (tombol C), dan **Rekam** (Enter).
   - Berhenti: hotkey yang sama lagi, atau klik ikon tray yang berubah merah.
   - Hasil MP4 disimpan di `Videos\Jepret\Rekaman Jepret <yyyy-MM-dd jam HH.mm.ss>.mp4`, disalin ke clipboard sebagai file, lalu Explorer dibuka dengan file itu terpilih.
   - Suara PC + mic digabung jadi **1 track** (acuan `AudioMix.swift`; suara PC 75%).
   - Bitrate mengikuti `RecordQuality.bitrate` di `Recorder.swift`. Target Hemat ±7–10 MB/menit di 1080p30.
4. **Gelembung muka (seperti Loom).**
   - Jendela bulat topmost tanpa bingkai, isi webcam **dicerminkan**, cincin putih 3 px.
   - Ukuran 140/200/280 px (diingat). Seret = pindah, juga saat merekam. Klik = ganti ukuran. Klik kanan = pilih ukuran / buka izin Kamera.
   - Muncul di pojok kiri bawah area pilihan (margin 24) dan mengikuti area sampai digeser manual.
   - Gelembung **ikut terekam** karena tampil di layar. Jendela Jepret lain (overlay, bar, bingkai merah, panel) **tidak boleh terekam**: pakai `SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)`.
   - Acuan: `FaceCam.swift`.

## Di luar v1 (jangan dikerjakan dulu)
Rekam meeting + rangkuman AI, Penjaga Mic, Bantu jawab, Pre-Record, tombol meeting melayang.

## Teknologi (usulan, boleh diganti dengan alasan)
- C# .NET 8 + WPF, satu solusi di `windows/` (mis. `windows/Jepret.Win/`).
- Rilis: `dotnet publish -c Release -r win-x64 --self-contained -p:PublishSingleFile=true` → satu `Jepret.exe`.
- Rekam layar: Windows.Graphics.Capture + Media Foundation (encoder hardware). Evaluasi dulu NuGet **ScreenRecorderLib** (rekam area, loopback + mic, H.264/HEVC hardware); cek lisensinya. Alternatif: implementasi sendiri, atau ffmpeg `ddagrab`.
- Webcam di gelembung: `Windows.Media.Capture.MediaCapture` + frame reader, atau NuGet **FlashCap**.
- Hotkey global (`RegisterHotKey`):
  - Usulan: Screenshot = `PrtSc` (sama seperti Lightshot di Windows), Rekam layar = `Ctrl+Shift+PrtSc`.
  - Kalau `PrtSc` dipakai Snipping Tool (Pengaturan → Aksesibilitas → Keyboard → "Use the Print screen key to open screen capture"), beri tahu owner cara mematikannya, dan sediakan cadangan `Ctrl+Alt+9` / `Ctrl+Alt+Shift+9`.
  - Jangan pakai `Ctrl+1..9`, karena bentrok dengan tab browser.
- Minimal Windows 10 2004 (untuk `WDA_EXCLUDEFROMCAPTURE`).

## Uji (wajib sebelum bilang "selesai")
Setara flag uji di versi Mac (`main.swift`):
- `Jepret.exe --selftest <out.png>`: render anotasi + 3 gaya sensor pada gambar sintetis. Dengan OCR: teks di area sensor tidak terbaca lagi.
- `Jepret.exe --record-test <out.mp4> <hemat|standar> <detik>`: rekam jendela uji yang bergerak, lalu tulis ukuran, durasi, resolusi, dan **MB/menit** ke `<out.mp4>.txt`.
- `Jepret.exe --facecam-test <folder>`: tampilkan gelembung → rekam 2,5 dtk → ambil frame → cek cincin putih gelembung ada di video, dan jendela bar/bingkai **tidak** ada. Hasil di `tes-kamera.txt` + frame PNG.
- `Jepret.exe --panel-snapshot <out.png>`: render panel kartu ke PNG.
- Uji tangan oleh owner: screenshot → salin → tempel di WhatsApp, rekam 30 dtk dengan muka + suara → putar file.

## Tahap kerja (lapor 1 baris per tahap)
1. Siapkan alat: Git, .NET 8 SDK (`winget install Microsoft.DotNet.SDK.8`). Scaffold proyek + ikon tray + panel kartu + `--panel-snapshot`. Build, lalu tunjukkan PNG panel.
2. Screenshot + anotasi + sensor + `--selftest`.
3. Rekam layar + suara + `--record-test` (catat MB/menit Hemat & Standar).
4. Gelembung muka + `--facecam-test`.
5. Publish `Jepret.exe`, tulis `windows/README.md` (cara pasang + izin Kamera/Mikrofon Windows), laporan akhir.

Selesai tiap tahap: commit di cabang `windows-v1` lalu push. PM di Mac memeriksa dari GitHub.
