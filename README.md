# Jepret

Pengganti Lightshot untuk Mac Apple Silicon. Native Swift/AppKit, tanpa upload ke internet.

## Pakai
- **Klik ikon Jepret di menu bar** → panel 4 kartu berikon: **Screenshot** (⌘9), **Rekam layar** (⇧⌘9), **Layar + muka** (rekam layar dengan gelembung kamera), **Rekam meeting + rangkum** (⇧⌘0). Di bawahnya status Penjaga Mic + meeting dan tombol Folder rekaman / Folder meeting. Esc atau klik di luar = tutup.
- **Pengaturan** (tombol di panel, atau klik kanan ikon): rekam layar saat meeting, tombol meeting melayang, proses ulang meeting, API key, Penjaga Mic, buka saat login, perbaiki izin.
- Saat merekam, klik ikon merah + timer tetap = berhenti (seperti dulu).
- Uji tampilan tanpa menu bar: `Jepret --panel-snapshot <out.png>` (+ `-rekam.png`, `-terdeteksi.png`).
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
  - **Kamera (muka) seperti Loom**: tombol kamera di bar rekam (atau tekan **C**) → gelembung bulat berisi muka muncul di pojok kiri bawah area. Gelembung benar-benar tampil di layar, jadi ikut terekam di MP4 (jendela Jepret lain tetap tidak terekam). **Seret** untuk pindah (juga saat merekam), **klik** untuk ganti ukuran (Kecil 140 / Sedang 200 / Besar 280 pt), klik kanan untuk pilih ukuran atau buka izin Kamera. Gambar dicerminkan seperti FaceTime. Pilihan nyala/mati + ukuran diingat. Izin Kamera diminta sekali saat pertama dinyalakan. Uji: `open -n -W /Applications/Jepret.app --args --facecam-test <folder>` (rekam 2× 2,5 dtk: dengan & tanpa pengecualian jendela gelembung → `tes-kamera.txt` + frame PNG).
  - Pilihan 30fps (default) atau 60fps (lebih halus, ±1,4× lebih besar: Hemat ±10 MB/menit, Standar ±19 MB/menit).
  - Hemat (HEVC, ukuran tampilan) ±7 MB/menit · Standar (H.264) ±14 MB/menit · Tajam (Retina penuh). Diukur dengan konten bergulir terus; layar yang diam jauh lebih kecil.
- Menu bar → "Buka saat login" supaya otomatis jalan.

## Pasang di Mac lain (dari GitHub)
Butuh Mac Apple Silicon, macOS 14+ (rekam mic di rekam layar: macOS 15+), dan Xcode Command Line Tools (`xcode-select --install`, Swift 5.9+). Tanpa dependensi lain untuk screenshot, rekam layar, dan rekam muka.
```bash
git clone <url repo ini> Jepret && cd Jepret
./scripts/build.sh                       # build + uji bawaan → build/Jepret.app
rm -rf /Applications/Jepret.app && cp -R build/Jepret.app /Applications/ && open /Applications/Jepret.app
```
- Saat pertama dipakai, macOS meminta izin **Rekam Layar** (wajib), **Mikrofon** (rekam suara/meeting), dan **Kamera** (rekam muka). Izin Rekam Layar butuh buka ulang Jepret setelah diberikan.
- Tanpa sertifikat "Jepret Local Signing", build ditandatangani ad-hoc: jalan normal, tapi izin Rekam Layar diminta ulang setiap kali build baru dipasang. Supaya tidak: buat sertifikat penandatanganan kode bernama persis `Jepret Local Signing` di Keychain Access (Certificate Assistant → Create a Certificate → Code Signing).
- ⌘9 bentrok dengan Lightshot: tutup Lightshot dulu.
- Rekam meeting + rangkuman butuh tambahan: `brew install whisper-cpp`, model Whisper di `~/Library/Application Support/Jepret/models/` ([ggml-large-v3-turbo-q5_0.bin](https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin) untuk transkrip, [ggml-small-q5_1.bin](https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin) untuk Bantu jawab), dan API key Anthropic sendiri (menu → Atur API key Anthropic…, disimpan di Keychain).
- Integrasi Touchbar Claude (status mic Discord) opsional; tanpa itu Penjaga Mic tetap jalan.

## Build & pasang
```bash
./scripts/build.sh
rm -rf /Applications/Jepret.app && cp -R build/Jepret.app /Applications/
```
`build.sh` menjalankan uji render (`Jepret --selftest`, termasuk uji Sensor: blur/mozaik/kotak pada gambar sintetis lalu OCR Vision memastikan email/NIK/telepon/nama tidak terbaca lagi) dan uji gabung suara (`Jepret --mixtest <folder>`: MP4 sintetis 2 nada → 1 track, tanpa memutar suara) sebelum membungkus `.app`.
Uji rekam nyata: `open -n -W /Applications/Jepret.app --args --record-test <out.mp4> hemat 4 30 systemMic` → ringkasan di `<out.mp4>.txt`.

Catatan: `build.sh` menandatangani dengan sertifikat lokal "Jepret Local Signing" di Keychain login, supaya izin Rekam Layar tetap berlaku antar build. Tanpa sertifikat itu, build jatuh ke ad-hoc dan izin diminta ulang tiap build.

## Penjaga Mic (bawaan nyala)
Cahaya tipis oranye di tepi semua layar selama ada aplikasi lain (Discord, Google Meet di browser, Zoom, …) yang membuka mikrofon, supaya tidak lupa mic masih terbuka.
- **Mode bawaan "Hanya saat ada suara"**: cahaya muncul saat aplikasi lain membuka mic **dan** ada suara masuk (±16 dB di atas derau ruangan) dalam 10 detik terakhir; sepi 10 detik → hilang. Alasannya: Discord tetap membuka mic walau di-mute, jadi "mic terbuka" saja bukan tanda mic nyala. Status mute Discord tidak dibaca (butuh izin Aksesibilitas). Akibatnya, kalau Discord di-mute lalu Anda bicara, cahaya tetap muncul sebagai pengingat bahwa Discord masih membuka mic.
- **Mode "Selalu saat mic terbuka"**: cahaya redup selama mic terbuka, lebih terang saat ada suara.
- **Discord mengikuti Touch Bar**: kalau Touchbar Claude jalan, ia menyiarkan status mic Discord (dibaca lewat izin Aksesibilitas miliknya) lewat notifikasi `com.touchbarclaude.discordMic` + file `~/Library/Application Support/TouchbarClaude/discord-mic.json`, dengan detak tiap 5 dtk. Jepret mengikutinya persis: **MIC ON** = cahaya menyala (terang saat ada suara, tetap tampil walau diam); **MUTE / tidak di voice** = Discord tidak memicu cahaya. Siaran tidak ada atau basi (>15 dtk) → Discord kembali ke mode di atas. Google Meet, Zoom, dan aplikasi lain tetap memakai mode di atas. Menu menampilkan mis. "Discord: MIC ON (dari Touch Bar)". Uji: `--mic-discord-test <folder>` (status disimulasikan lewat siaran uji).
- Garis 3 pt (Tipis) atau 5 pt (Sedang) + glow lembut ±12 pt ke dalam, muncul/hilang dengan fade 0,3 dtk. Tembus klik, di semua layar, semua Spaces, dan di atas aplikasi layar penuh. Tidak ikut terlihat saat berbagi layar / rekam layar.
- Menu → **Penjaga Mic**: nama aplikasi yang membuka mic + status cahaya + perangkat input (ikut berganti kalau AirPods dipasang), Nyala/Mati, mode (Hanya saat ada suara / Selalu saat mic terbuka), Tipis/Sedang, warna Oranye/Merah/Kuning, dan "Sembunyikan saat Jepret sendiri merekam" (bawaan mati).
- `com.apple.replayd` (layanan rekam layar/tangkap suara macOS) tidak dihitung: utilitas seperti Vorssaint memakainya sepanjang hari untuk menangkap suara app, sehingga cahaya menyala tanpa ada app meeting (22 Des 2026). Akibatnya, rekam layar + mic oleh app lain lewat ScreenCaptureKit tidak memicu cahaya; ikon mic macOS di menu bar tetap tampil.
- Hemat daya: hanya listener CoreAudio (tanpa polling); jendela cahaya dibuat hanya saat mic aktif. Pemakaian mic oleh Jepret sendiri (rekam meeting, pengukur level) tidak dihitung; pengukur level hanya hidup setelah aplikasi lain membuka mic dan mati begitu mereka menutupnya.
- Kecerahan dibaca dari level mic selama cahaya tampil (memakai izin Mikrofon Jepret yang sudah ada). Suaranya langsung dibuang, tidak direkam/disimpan. Karena itu macOS bisa ikut menampilkan Jepret di daftar "mikrofon sedang dipakai".
- Uji tanpa memutar suara: `open -n -W build/Jepret.app --args --mic-guard-test <folder>` (proses pembantu `--mic-hold` membuka mic sebentar) → `tes-mic.txt` + screenshot layar penuh.

## Rekam meeting + rangkuman (⌘⇧0)

1. Mulai meeting di Discord/Google Meet → tekan **⌘⇧0** (atau menu → Rekam meeting + rangkum).
2. Ikon menu bar jadi mic merah + timer. Selesai meeting → klik ikon (atau ⌘⇧0 lagi).
3. Jepret mentranskrip (Whisper lokal, Bahasa Indonesia) lalu merangkum dengan Claude → `rangkuman.md` terbuka otomatis.

Hasil di `~/Documents/Jepret Meeting/Meeting <tanggal>/`: `rangkuman.md`, `transkrip.md`, `suara-peserta.m4a`, `suara-saya.m4a` (±16 MB/jam per track), dan kalau **Rekam layar juga** nyala: `layar.mp4` + folder `layar/` (plus `layar-2.mp4` + `layar-2/` dst. kalau ada monitor tambahan).

### Rekam layar juga (bawaan nyala)
Saat rekam meeting, **semua layar yang tersambung saat mulai rekam** ikut direkam penuh, masing-masing ke file sendiri (Hemat, HEVC, 30fps, ukuran tampilan, tanpa suara; suara tetap di 2 track m4a):
- **Layar 1** = layar yang ada menu bar → `layar.mp4` + `layar/` (sama seperti dulu, jadi meeting lama tetap jalan).
- **Layar 2, 3, …** → `layar-2.mp4` + `layar-2/`, dst. Label otomatis "Layar 1 (monitor)", "Layar 2 (MacBook)" sesuai jenis layarnya.
- Jendela Jepret (tombol melayang, Bantu jawab) tidak ikut terekam di layar mana pun. Matikan/nyalakan lewat menu → **Rekam layar juga**, atau klik kanan tab rekam di tepi layar; pilihan diingat.
- Satu layar gagal direkam → layar lain dan suara tetap jalan (dicatat di log). Monitor dicabut di tengah meeting → rekaman layar itu berhenti rapi di detik itu, sisanya jalan terus. Monitor yang baru dipasang setelah mulai tidak ikut direkam.
- **Gambar kunci** di `layar/` (dan `layar-2/`, dst.; JPG 1280px, ±40–200 KB): diambil saat mulai, tiap 30 detik selama layar bergerak, dan saat layar berubah besar (>6% piksel berubah warna) lalu diam lagi (≥2 detik sejak gambar sebelumnya). Nama file = detik di video layar itu (`00-12-34.jpg`). Daftar, label layar, dan selisih waktunya di `layar/info.json` (per layar).
- **Rangkuman**: Claude menerima transkrip + maks. 40 gambar kunci yang paling berbeda dari **semua layar** (dipilih otomatis). Separuh jatah dibagi rata per layar, separuh lagi untuk layar yang lebih sering berubah (contoh: 100 vs 15 gambar kunci → 29 + 11). Tiap gambar berlabel, mis. `[12:34 · Layar 2 (MacBook)]`. Claude menambah bagian **Yang Terlihat di Layar** (momen penting + menit + layarnya) dan memakai angka/teks di layar untuk bagian lain. ±1.400 token per gambar, jadi biaya rangkuman tidak naik walau layarnya dua.
- **Stempel waktu** di `transkrip.md` dan rangkuman = detik di `layar.mp4`. Gambar layar lain sudah digeser ke waktu yang sama. Suara pre-record sebelum layar mulai direkam ditulis negatif (`[-01:20]`).
- `rangkuman.html` menampilkan gambar kunci per momen dengan label layarnya; klik gambar untuk memutar video layar yang benar (`layar.mp4` atau `layar-2.mp4`) dari menit itu.
- Ukuran per layar (layar 1680×1050, terukur): layar diam/sesekali berubah ±1,6–2,8 MB/menit, slide ganti tiap 3 detik ±5 MB/menit, teks bergulir terus (terburuk) ±9,7 MB/menit. **Dua layar ±2× ukuran** (meeting 1 jam biasa ±200–350 MB, terburuk ±1,2 GB). Disk hampir penuh → matikan "Rekam layar juga" atau hapus `layar*.mp4` meeting lama yang sudah dirangkum (gambar kunci + rangkuman tetap ada).
- Uji tanpa memutar suara: `open -n -W /Applications/Jepret.app --args --meeting-screen-test <folder> 10 slide 3` (slide ganti tiap 3 detik di tiap layar, 3 detik pre-record; `gerak` = teks bergulir; tambah `cabut` di akhir untuk meniru monitor terakhir dicabut di tengah) → ringkasan per layar + uji pilih gambar & `rangkuman.html` (tanpa panggil Claude) di `<folder>/tes-layar.txt`.

Kebutuhan sekali pasang:
- `brew install whisper-cpp`
- Model `ggml-large-v3-turbo-q5_0.bin` di `~/Library/Application Support/Jepret/models/`
- API key Anthropic: menu → Atur API key Anthropic… (disimpan di Keychain)

Pakai headset supaya suara peserta tidak masuk ke mic (gema dobel dibuang otomatis, tapi headset lebih bersih).

Hasilnya `rangkuman.html` (terbuka otomatis di browser) dan `rangkuman.md`. Halaman HTML punya angka kunci, keputusan, tugas yang bisa dicentang dan disaring per PIC. Buat ulang tanpa API: `Jepret --meeting-html <folder>`.

### Bantu jawab
Saat merekam meeting, klik **Bantu jawab** di bawah tombol melayang atau tekan ⌘⇧8. Jepret mentranskrip 45 detik terakhir dari track yang paling keras dengan model kecil `ggml-small-q5_1.bin`, lalu Claude Sonnet menulis 3 saran siap ucap (±14 detik di M1 8GB). Uji: `Jepret --meeting-help <folder> <detik-mulai> <hasil.txt>`.

### Pre-Record
Pilih 1, 5, atau 10 menit (atau Mati) lewat klik kanan (atau tahan) tab rekam di tepi layar. Selama meeting terdeteksi, suara disimpan di memori, bukan file. Saat **REKAM MEETING** diklik, durasi itu ikut masuk ke awal rekaman. Kalau tidak direkam, suaranya dibuang.

### Tombol melayang + pengingat
Tab hitam ramping (28 pt) menempel rata di tepi kanan (atau kiri) layar MacBook, selalu terlihat penuh: ikon mic kecil di atas, teks vertikal **REKAM MEETING**; saat merekam **● 12:34 BERHENTI**. Selalu di atas jendela lain, ikut di semua Spaces dan layar penuh (matikan lewat menu → Tombol meeting melayang).
- **Klik** = mulai/berhenti. **Klik kanan, Ctrl-klik, atau tahan 0,5 detik** = opsi (Pre-Record, Rekam layar juga). Bantu jawab muncul di samping tab saat merekam.
- **✕ Batal** (segmen kecil di bawah tab saat merekam, juga di menu klik kanan): minta konfirmasi dulu (**Lanjut merekam** = bawaan/Enter, **Hapus rekaman** merah). Kalau dihapus: rekaman berhenti, tidak ditranskrip/dirangkum, dan folder meeting (suara, `layar.mp4`, gambar kunci) dipindah ke **Trash** (bisa dikembalikan). Uji: `--meeting-cancel-test <folder>` dan `--cancel-dialog-snapshot <out.png>`.
- **Seret** naik-turun sepanjang tepi; gerakan < 5 pt tetap dihitung klik. Dilepas jauh dari tepi → menempel lagi ke tepi terdekat; di tepi kiri teks dibaca dari bawah ke atas. Sisi + tinggi diingat.
- Tidak naik ke pita atas layar (±56 pt di bawah menu bar), jadi tidak menutupi tombol merah-kuning-hijau jendela yang dimaksimalkan; tidak turun ke Dock.
- Monitor eksternal dicabut/dipasang → tetap di layar MacBook dan dijepit ke dalam batas layar. Laptop tertutup → layar utama.
- Garis tepi berkedip oranye = meeting terdeteksi tapi belum direkam; kuning = meeting sepertinya selesai tapi rekaman masih jalan.
- Uji: `open -n -W build/Jepret.app --args --float-dock-test <folder>` (posisi uji sendiri, pengaturan tidak disentuh) → `tes-tepi.txt` + potongan screenshot.
- **Record Voice Now** — klik untuk mulai.
- **Record Voice Now · 3:20** (garis oranye berkedip) — Discord/browser (Meet)/Zoom/Teams sedang memakai mic + speaker tapi belum direkam.
- **12:34** merah — sedang merekam, klik untuk stop & rangkum.
- **… · Selesai? Stop** (garis kuning) — mic aplikasi meeting sudah mati ±15 detik tapi rekaman masih jalan.
Deteksi lewat CoreAudio (macOS 14.4+), tanpa izin tambahan. Cek manual: `Jepret --meeting-detect`.
