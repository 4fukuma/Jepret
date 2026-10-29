# Jepret

Pengganti Lightshot untuk Mac Apple Silicon. Native Swift/AppKit, tanpa upload ke internet.

## Pakai
- **⌘9** (sama seperti Lightshot), atau ikon kamera di menu bar → seret untuk memilih area.
- Alat: Pilih/geser (V), Pena (P), Garis (L), Panah (A), Kotak (R), Stabilo (M), Teks (T). Scroll mouse = tebal garis.
- **⌘C / Enter** salin ke clipboard · **⌘S** simpan PNG · **⌘Z** urungkan · **Esc** batal.
- **⌘⇧9** rekam layar: pilih area → pilih suara (tanpa / suara Mac / mikrofon) & kualitas → **Rekam** (Enter).
  Berhenti: **⌘⇧9** lagi atau klik ikon merah + timer di menu bar. File MP4 masuk `~/Movies/Jepret`, tersalin ke clipboard, dan ditunjukkan di Finder.
  - Pilihan 30fps (default) atau 60fps (lebih halus, ±1,4× lebih besar: Hemat ±10 MB/menit, Standar ±19 MB/menit).
  - Hemat (HEVC, ukuran tampilan) ±7 MB/menit · Standar (H.264) ±14 MB/menit · Tajam (Retina penuh). Diukur dengan konten bergulir terus; layar yang diam jauh lebih kecil.
- Menu bar → "Buka saat login" supaya otomatis jalan.

## Build & pasang
```bash
./scripts/build.sh
rm -rf /Applications/Jepret.app && cp -R build/Jepret.app /Applications/
```
`build.sh` menjalankan uji render (`Jepret --selftest`) sebelum membungkus `.app`.

Catatan: `build.sh` menandatangani dengan sertifikat lokal "Jepret Local Signing" di Keychain login, supaya izin Rekam Layar tetap berlaku antar build. Tanpa sertifikat itu, build jatuh ke ad-hoc dan izin diminta ulang tiap build.
