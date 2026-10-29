# Jepret

Pengganti Lightshot untuk Mac Apple Silicon. Native Swift/AppKit, tanpa upload ke internet.

## Pakai
- **⌘⇧9** (atau ikon kamera di menu bar) → seret untuk memilih area.
- Alat: Pilih/geser (V), Pena (P), Garis (L), Panah (A), Kotak (R), Stabilo (M), Teks (T). Scroll mouse = tebal garis.
- **⌘C / Enter** salin ke clipboard · **⌘S** simpan PNG · **⌘Z** urungkan · **Esc** batal.
- Menu bar → "Buka saat login" supaya otomatis jalan.

## Build & pasang
```bash
./scripts/build.sh
rm -rf /Applications/Jepret.app && cp -R build/Jepret.app /Applications/
```
`build.sh` menjalankan uji render (`Jepret --selftest`) sebelum membungkus `.app`.

Catatan: tanda tangan ad-hoc, jadi setiap build baru macOS minta izin Rekam Layar lagi.
