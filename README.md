# Jepret

Pengganti Lightshot untuk Mac Apple Silicon. Native Swift/AppKit, tanpa upload ke internet.

## Pakai
- **⌘9** (sama seperti Lightshot), atau ikon kamera di menu bar → seret untuk memilih area.
- Alat: Pilih/geser (V), Pena (P), Garis (L), Panah (A), Kotak (R), Stabilo (M), Teks (T), Sensor (S). Scroll mouse = tebal garis.
- **Sensor (S)** — tarik kotak di atas data (ID, email, nama PT) untuk menyamarkannya. 3 gaya, pilih lewat tombol kecil di sebelah ikon Sensor atau tekan **S** lagi untuk ganti; pilihan terakhir diingat:
  - **Blur** — Gaussian kuat (tepi di-clamp, tanpa bayangan gelap), tak terbaca.
  - **Mozaik halus** — blok piksel seukuran ±⅓ tinggi area + blur tipis supaya rapi.
  - **Kotak solid** — kotak bersudut bulat, warna sesuai pilihan.
  Efek dihitung dari piksel asli dan ikut tertanam di hasil salin/PNG (sama persis dengan preview, teks asli tidak tersimpan). Klik sensor untuk memilih → geser, tarik pegangan untuk ubah ukuran, **Delete** untuk hapus.
  - **Sensor otomatis** (ikon tongkat ajaib): OCR lokal (Vision) mencari email, nomor telepon, dan angka ≥8 digit (NIK/rekening), lalu memasang sensor bergaris oranye. Klik + Delete untuk membuang saran yang tidak perlu.
- **⌘C / Enter** salin ke clipboard · **⌘S** simpan PNG · **⌘Z** urungkan · **Esc** batal.
- **⌘⇧9** rekam layar: pilih area → pilih suara & kualitas → **Rekam** (Enter).
  - Tombol suara (klik untuk ganti): Tanpa suara → **Suara Mac** (default) → **Suara Mac + Mikrofon** (ikon speaker + mic) → Mikrofon saja.
  - "Suara Mac + Mikrofon": suara laptop (video, Discord, musik) dan suara Anda direkam ke 2 track, lalu saat berhenti digabung jadi **satu track audio** di MP4 (video tidak di-encode ulang), jadi terdengar di semua pemutar/WhatsApp/sosmed. Suara Mac diturunkan sedikit (75%) supaya suara bicara tidak tenggelam. Mikrofon butuh macOS 15+.
  Berhenti: **⌘⇧9** lagi atau klik ikon merah + timer di menu bar. File MP4 masuk `~/Movies/Jepret`, tersalin ke clipboard, dan ditunjukkan di Finder.
  - Pilihan 30fps (default) atau 60fps (lebih halus, ±1,4× lebih besar: Hemat ±10 MB/menit, Standar ±19 MB/menit).
  - Hemat (HEVC, ukuran tampilan) ±7 MB/menit · Standar (H.264) ±14 MB/menit · Tajam (Retina penuh). Diukur dengan konten bergulir terus; layar yang diam jauh lebih kecil.
- Menu bar → "Buka saat login" supaya otomatis jalan.

## Build & pasang
```bash
./scripts/build.sh
rm -rf /Applications/Jepret.app && cp -R build/Jepret.app /Applications/
```
`build.sh` menjalankan uji render (`Jepret --selftest`, termasuk uji Sensor: blur/mozaik/kotak pada gambar sintetis lalu OCR Vision memastikan email/NIK/telepon/nama tidak terbaca lagi) dan uji gabung suara (`Jepret --mixtest <folder>`: MP4 sintetis 2 nada → 1 track, tanpa memutar suara) sebelum membungkus `.app`.
Uji rekam nyata: `open -n -W /Applications/Jepret.app --args --record-test <out.mp4> hemat 4 30 systemMic` → ringkasan di `<out.mp4>.txt`.

Catatan: `build.sh` menandatangani dengan sertifikat lokal "Jepret Local Signing" di Keychain login, supaya izin Rekam Layar tetap berlaku antar build. Tanpa sertifikat itu, build jatuh ke ad-hoc dan izin diminta ulang tiap build.

## Rekam meeting + rangkuman (⌘⇧0)

1. Mulai meeting di Discord/Google Meet → tekan **⌘⇧0** (atau menu → Rekam meeting + rangkum).
2. Ikon menu bar jadi mic merah + timer. Selesai meeting → klik ikon (atau ⌘⇧0 lagi).
3. Jepret mentranskrip (Whisper lokal, Bahasa Indonesia) lalu merangkum dengan Claude → `rangkuman.md` terbuka otomatis.

Hasil di `~/Documents/Jepret Meeting/Meeting <tanggal>/`: `rangkuman.md`, `transkrip.md`, `suara-peserta.m4a`, `suara-saya.m4a` (±16 MB/jam per track).

Kebutuhan sekali pasang:
- `brew install whisper-cpp`
- Model `ggml-large-v3-turbo-q5_0.bin` di `~/Library/Application Support/Jepret/models/`
- API key Anthropic: menu → Atur API key Anthropic… (disimpan di Keychain)

Pakai headset supaya suara peserta tidak masuk ke mic (gema dobel dibuang otomatis, tapi headset lebih bersih).

Hasilnya `rangkuman.html` (terbuka otomatis di browser) dan `rangkuman.md`. Halaman HTML punya angka kunci, keputusan, tugas yang bisa dicentang dan disaring per PIC. Buat ulang tanpa API: `Jepret --meeting-html <folder>`.

### Bantu jawab
Saat merekam meeting, klik **Bantu jawab** di bawah tombol melayang atau tekan ⌘⇧8. Jepret mentranskrip 45 detik terakhir dari track yang paling keras dengan model kecil `ggml-small-q5_1.bin`, lalu Claude Sonnet menulis 3 saran siap ucap (±14 detik di M1 8GB). Uji: `Jepret --meeting-help <folder> <detik-mulai> <hasil.txt>`.

### Pre-Record
Pilih 1, 5, atau 10 menit (atau Mati) dari panah di tombol melayang. Selama meeting terdeteksi, suara disimpan di memori, bukan file. Saat **Record Voice Now** ditekan, durasi itu ikut masuk ke awal rekaman. Kalau tidak direkam, suaranya dibuang.

### Tombol melayang + pengingat
Kapsul kecil selalu di atas layar (geser untuk pindah, posisi diingat; matikan lewat menu → Tombol meeting melayang).
- **Record Voice Now** — klik untuk mulai.
- **Record Voice Now · 3:20** (garis oranye berkedip) — Discord/browser (Meet)/Zoom/Teams sedang memakai mic + speaker tapi belum direkam.
- **12:34** merah — sedang merekam, klik untuk stop & rangkum.
- **… · Selesai? Stop** (garis kuning) — mic aplikasi meeting sudah mati ±15 detik tapi rekaman masih jalan.
Deteksi lewat CoreAudio (macOS 14.4+), tanpa izin tambahan. Cek manual: `Jepret --meeting-detect`.
