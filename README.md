# Jepret

Pengganti Lightshot untuk Mac Apple Silicon. Native Swift/AppKit, tanpa upload ke internet.

## Pakai
- **⌘9** (sama seperti Lightshot), atau ikon kamera di menu bar → seret untuk memilih area.
- Alat: Pilih/geser (V), Pena (P), Garis (L), Panah (A), Kotak (R), Stabilo (M), Teks (T). Scroll mouse = tebal garis.
- **⌘C / Enter** salin ke clipboard · **⌘S** simpan PNG · **⌘Z** urungkan · **Esc** batal.
- Menu bar → "Buka saat login" supaya otomatis jalan.

## Build & pasang
```bash
./scripts/build.sh
rm -rf /Applications/Jepret.app && cp -R build/Jepret.app /Applications/
```
`build.sh` menjalankan uji render (`Jepret --selftest`) sebelum membungkus `.app`.

Catatan: `build.sh` menandatangani dengan sertifikat lokal "Jepret Local Signing" di Keychain login, supaya izin Rekam Layar tetap berlaku antar build. Tanpa sertifikat itu, build jatuh ke ad-hoc dan izin diminta ulang tiap build.
