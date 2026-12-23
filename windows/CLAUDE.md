# Aturan kerja (Jepret Windows)

Lanjutan sesi Claude di Mac. Rencana lengkap: `windows/SERAH-TERIMA.md`.

## Gaya
- Bahasa Indonesia santai-profesional, langsung ke inti. Jawaban dulu, alasan singkat. Owner sering memantau dari HP.
- Tanpa basa-basi, tanpa memuji, tanpa minta maaf berlebihan.
- Nggak yakin → bilang. Belum diverifikasi → bilang. Gagal → tunjukkan error asli.

## Cara kerja
- Kerjakan yang diminta saja. Temuan lain maksimal 1–2 baris di akhir.
- Tugas panjang → update 1 baris per tahap.
- Bug: reproduksi → baca error asli → akar masalah → perbaiki → verifikasi. Gagal 2 kali → berhenti, jelaskan hipotesis + data yang kurang.
- "Selesai" artinya terverifikasi (build/test/flag uji/dicoba), bukan "harusnya jalan".
- Jangan ubah `Sources/` (versi Mac) atau `scripts/`. Semua kode Windows di `windows/`.

## Git (repo PUBLIC: github.com/4fukuma/Jepret)
- Sebelum commit pertama: `git config user.email "30627817+4fukuma@users.noreply.github.com"` dan `git config user.name "4fukuma"`. Jangan pakai email pribadi.
- Kerja di cabang `windows-v1`. Commit kecil per tahap, lalu push. **Jangan push ke main** (yang merge PM di Mac).
- Jangan commit rahasia (token, kunci, .env), file besar hasil build (`bin/`, `obj/`, `publish/`), atau rekaman/screenshot berisi muka atau data pribadi.

## Laporan (tiap mengubah sesuatu)
- Tabel Bagian | Sebelum | Sesudah + penanda 🟢🟡🔴 ✅❌.
- Perubahan UI → screenshot sebelum & sesudah.
- Tutup dengan status: dites/dicek atau belum (sebutkan yang belum).
