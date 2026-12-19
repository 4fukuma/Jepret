import AppKit
import AVFoundation

/// `open -n Jepret.app --args --record-test <out.mp4> <hemat|standar|tajam> <detik>`
/// Menampilkan jendela uji yang bergerak (teks bergulir + kotak bergerak, meniru layar kerja),
/// merekamnya, lalu menulis ringkasan ukuran ke <out.mp4>.txt.
enum RecordTest {
    @MainActor
    static func run(path: String, quality: RecordQuality, seconds: Double, fps: Int = 30, audio: RecordAudio = .none) {
        let screen = NSScreen.main!
        let rect = NSRect(x: 0, y: 0, width: min(1440, screen.frame.width), height: min(900, screen.frame.height - 40))
        let window = NSWindow(contentRect: rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .statusBar
        let view = MovingView(frame: NSRect(origin: .zero, size: rect.size))
        window.contentView = view
        window.orderFrontRegardless()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / Double(fps), repeats: true) { _ in
            MainActor.assumeIsolated { view.tick += 1; view.needsDisplay = true }
        }

        let url = URL(fileURLWithPath: path)
        let recorder = Recorder()
        Task { @MainActor in
            var report = ""
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
                try await recorder.start(screen: screen, rect: rect, quality: quality, audio: audio,
                                         outputURL: url, showBorder: false, excludeSelf: false, fps: fps)
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                let out = await recorder.stop()
                timer.invalidate()
                window.orderOut(nil)
                guard let out else { throw RecorderError.writerFailed("tidak ada file") }
                let bytes = (try FileManager.default.attributesOfItem(atPath: out.path)[.size] as? NSNumber)?.doubleValue ?? 0
                let asset = AVURLAsset(url: out)
                let duration = try await asset.load(.duration).seconds
                let track = try await asset.loadTracks(withMediaType: .video).first
                let size = try await track?.load(.naturalSize) ?? .zero
                let mb = bytes / 1_048_576
                let frames = try await track?.load(.nominalFrameRate) ?? 0
                report = String(format: "OK %@ %dfps(nominal %.0f) %.0fx%.0f durasi=%.1fs ukuran=%.2fMB => %.1f MB/menit",
                                quality.label, fps, frames, size.width, size.height, duration, mb, mb / duration * 60)
                var audioInfo: [String] = []
                for t in try await asset.loadTracks(withMediaType: .audio) {
                    let range = try await t.load(.timeRange)
                    let ch = try await t.load(.formatDescriptions).first?.audioStreamBasicDescription?.mChannelsPerFrame ?? 0
                    audioInfo.append(String(format: "%dch %.1fs", ch, range.duration.seconds))
                }
                report += " suara=\(audio) trackAudio=\(audioInfo.count) [\(audioInfo.joined(separator: ", "))]"
            } catch {
                report = "ERROR \(error.localizedDescription)"
            }
            try? report.write(toFile: path + ".txt", atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    final class MovingView: NSView {
        var tick = 0
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.black]
            let lineH: CGFloat = 22
            let offset = CGFloat(tick * 2).truncatingRemainder(dividingBy: lineH)
            var y = bounds.maxY + offset
            var i = tick * 2 / Int(lineH)
            while y > -lineH {
                ("Baris \(i): Pesanan masuk dari pelanggan, ongkir dihitung, CS membalas chat dengan cepat." as NSString)
                    .draw(at: NSPoint(x: 40, y: y), withAttributes: attrs)
                y -= lineH
                i += 1
            }
            let x = CGFloat((tick * 6) % Int(bounds.width - 120))
            NSColor.systemBlue.setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: bounds.midY - 40, width: 120, height: 80), xRadius: 10, yRadius: 10).fill()
        }
    }
}

/// `open -n -W Jepret.app --args --meeting-screen-test <folder> <detik> [slide|gerak] [detik-siaga] [cabut]`
/// Rekam meeting (suara Mac saja, tanpa mic, tanpa memutar suara) + semua layar dengan jendela uji
/// di depan tiap layar, lalu tulis ringkasan per layar ke <folder>/tes-layar.txt.
/// slide = ganti slide tiap 3 detik (uji gambar kunci "layar berubah"), gerak = teks bergulir terus (ukuran terburuk).
/// cabut = di tengah rekaman, stream layar terakhir dihentikan (meniru monitor dicabut).
/// Sesudahnya: uji pilih gambar untuk Claude + rangkuman.html dari rangkuman.md contoh (tanpa panggil API).
enum MeetingScreenTest {
    static let slides = [
        ("Omzet November", "Rp 120.000.000 · naik 18% dari Oktober", NSColor(red: 0.05, green: 0.42, blue: 0.36, alpha: 1)),
        ("Target Desember", "500 order per hari · fokus Shopee & TikTok", NSColor(red: 0.13, green: 0.26, blue: 0.62, alpha: 1)),
        ("Masalah ongkir", "Ongkir Jawa Timur naik 12% sejak 1 Desember", NSColor(red: 0.62, green: 0.2, blue: 0.12, alpha: 1)),
        ("Keputusan", "Promo gratis ongkir mulai 20 Desember", NSColor(red: 0.35, green: 0.18, blue: 0.55, alpha: 1)),
    ]

    @MainActor
    static func run(folder: URL, seconds: Double, moving: Bool, standby: Double, unplug: Bool = false) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let displays = Array(NSScreen.screens.prefix(Meeting.maxScreens))
        guard !displays.isEmpty else { exit(1) }
        // Satu jendela uji per layar; slide tiap layar digeser supaya isinya beda.
        var windows: [NSWindow] = []
        var slideViews: [SlideView] = []
        var movers: [RecordTest.MovingView] = []
        for (i, screen) in displays.enumerated() {
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = .statusBar
            let slide = SlideView(frame: NSRect(origin: .zero, size: screen.frame.size))
            slide.shift = i
            slide.index = i % slides.count
            slide.screenName = "Layar \(i + 1)"
            let mover = RecordTest.MovingView(frame: NSRect(origin: .zero, size: screen.frame.size))
            window.contentView = moving ? mover : slide
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
            slideViews.append(slide)
            movers.append(mover)
        }
        let began = Date()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated {
                if moving { for m in movers { m.tick += 1; m.needsDisplay = true }; return }
                let step = Int(Date().timeIntervalSince(began) / 3)
                for v in slideViews {
                    let i = (step + v.shift) % slides.count
                    if i != v.index { v.index = i; v.needsDisplay = true }
                }
            }
        }

        Task { @MainActor in
            var lines: [String] = []
            let rec = MeetingRecorder()
            do {
                try await Task.sleep(nanoseconds: 300_000_000)
                if standby > 0 {
                    Meeting.persistPreroll = false
                    Meeting.prerollSeconds = 600
                    try await rec.startStandby()
                    try await Task.sleep(nanoseconds: UInt64(standby * 1e9))
                }
                try await rec.start(folder: folder, useMic: false, recordScreen: true, screenExcludesSelf: false)
                lines.append("layar tersambung=\(displays.count) direkam=\(rec.screenLabels.count): \(rec.screenLabels.joined(separator: ", "))")
                for e in rec.screenErrors { lines.append("GAGAL mulai \(e)") }
                guard rec.screenRecording else { throw rec.screenError ?? CaptureError.noDisplays }
                if unplug, displays.count > 1 {
                    try await Task.sleep(nanoseconds: UInt64(seconds / 2 * 1e9))
                    await rec.simulateScreenLoss(index: displays.count)
                    lines.append(String(format: "tiru cabut: layar %d dihentikan di detik %.1f", displays.count, seconds / 2))
                    try await Task.sleep(nanoseconds: UInt64(seconds / 2 * 1e9))
                } else {
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                }
                _ = await rec.stop()
                timer.invalidate()
                windows.forEach { $0.orderOut(nil) }

                let screens = ScreenInfo.loadAll(folder: folder)
                lines.append("file layar=\(screens.count)")
                for info in screens {
                    let video = folder.appendingPathComponent(info.videoFile)
                    let bytes = (try FileManager.default.attributesOfItem(atPath: video.path)[.size] as? NSNumber)?.doubleValue ?? 0
                    let asset = AVURLAsset(url: video)
                    let duration = try await asset.load(.duration).seconds
                    let track = try await asset.loadTracks(withMediaType: .video).first
                    let size = try await track?.load(.naturalSize) ?? .zero
                    let codec = (try await track?.load(.formatDescriptions).first).map { CMFormatDescriptionGetMediaSubType($0) } ?? 0
                    let fourcc = String(bytes: withUnsafeBytes(of: codec.bigEndian) { Array($0) }, encoding: .ascii) ?? "?"
                    let mb = bytes / 1_048_576
                    lines.append(String(format: "OK %@ [%@] %@ %.0fx%.0f durasi=%.1fs ukuran=%.2fMB => %.1f MB/menit",
                                        info.videoFile, info.title, fourcc, size.width, size.height, duration, mb, mb / max(duration, 0.1) * 60))
                    lines.append(String(format: "  suara mulai %.2fs sebelum layar ini (pre-record %.0fs)", info.audioLead, standby))
                    lines.append("  \(info.framesDir)/ gambar kunci=\(info.frames.count): " + info.frames.map { "\($0.file)@\($0.seconds)s(\($0.reason))" }.joined(separator: ", "))
                    let firstURL = info.frames.first.map { folder.appendingPathComponent(info.framesDir).appendingPathComponent($0.file) }
                    if let firstURL, let img = NSImage(contentsOf: firstURL), let rep = img.representations.first {
                        let kb = ((try? FileManager.default.attributesOfItem(atPath: firstURL.path)[.size] as? Int) ?? 0) / 1024
                        lines.append("  gambar pertama \(rep.pixelsWide)x\(rep.pixelsHigh) \(kb)KB")
                    }
                }
                for name in [Meeting.othersFile, Meeting.mineFile] {
                    guard let f = try? AVAudioFile(forReading: folder.appendingPathComponent(name)) else { lines.append("\(name): tidak ada"); continue }
                    lines.append(String(format: "%@: durasi=%.1fs", name, Double(f.length) / f.fileFormat.sampleRate))
                }
                lines += dryRun(folder: folder, screens: screens)
            } catch {
                lines.append("ERROR \(error.localizedDescription)")
            }
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("tes-layar.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// Pilih gambar untuk Claude (tanpa mengirim) + rangkuman.html dari rangkuman.md contoh yang menyebut tiap layar.
    @MainActor
    static func dryRun(folder: URL, screens: [ScreenInfo]) -> [String] {
        var lines: [String] = []
        let shots = MeetingProcessor.screenShots(folder: folder, screens: screens)
        let perScreen = Dictionary(grouping: shots, by: { $0.screen ?? "Layar 1" }).mapValues(\.count)
        lines.append("pilih gambar untuk Claude: \(shots.count) (maks \(Summarizer.maxShots)) per layar: "
                     + perScreen.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))
        if let blocks = Summarizer.userContent(transcript: "-", title: "uji", duration: "-", shots: shots) as? [[String: Any]] {
            let labels = blocks.compactMap { $0["text"] as? String }.filter { $0.hasPrefix("[") }
            lines.append("label di prompt: " + labels.prefix(6).joined(separator: " ") + (labels.count > 6 ? " …" : ""))
        }
        let moments = screens.compactMap { info -> String? in
            guard let f = info.frames.dropFirst().first ?? info.frames.first else { return nil }
            let t = MeetingProcessor.signedClock(f.seconds + info.offset(base: screens.first?.audioLead ?? 0))
            return "- [\(t) · Layar \(info.screen)] **Uji \(info.title):** gambar \(f.file)."
        }
        let md = "# Rangkuman — uji\n\n## Ringkasan\nUji dua layar.\n\n## \(MeetingPage.screenTitle)\n" + moments.joined(separator: "\n") + "\n"
        do {
            try md.write(to: folder.appendingPathComponent("rangkuman.md"), atomically: true, encoding: .utf8)
            let html = try String(contentsOf: MeetingPage.write(folder: folder), encoding: .utf8)
            let links = html.matches(of: #/href="(layar[^"#]*\.mp4#t=\d+)"/#).map { String($0.1) }
            let imgs = html.matches(of: #/src="(layar[^"]*\.jpg)"/#).map { String($0.1) }
            let ok = screens.allSatisfy { info in links.contains { $0.hasPrefix(info.videoFile + "#") } }
            lines.append("\(ok ? "OK" : "GAGAL") rangkuman.html tautan=\(links.joined(separator: " ")) gambar=\(imgs.joined(separator: " "))")
        } catch {
            lines.append("GAGAL rangkuman.html: \(error.localizedDescription)")
        }
        return lines
    }

    final class SlideView: NSView {
        var index = 0
        var shift = 0
        var screenName = ""
        override func draw(_ dirtyRect: NSRect) {
            let (title, body, color) = MeetingScreenTest.slides[index]
            color.setFill()
            bounds.fill()
            NSColor(white: 1, alpha: 0.12).setFill()
            NSRect(x: 0, y: 0, width: bounds.width * CGFloat(index + 1) / CGFloat(MeetingScreenTest.slides.count), height: 18).fill()
            let big: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 72, weight: .bold), .foregroundColor: NSColor.white]
            let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 40, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.9)]
            ("Slide \(index + 1): \(title)" as NSString).draw(at: NSPoint(x: 90, y: bounds.midY + 30), withAttributes: big)
            (body as NSString).draw(at: NSPoint(x: 90, y: bounds.midY - 50), withAttributes: small)
            if !screenName.isEmpty { (screenName as NSString).draw(at: NSPoint(x: 90, y: bounds.midY - 130), withAttributes: small) }
        }
    }
}

/// `open -n -W Jepret.app --args --float-dock-test <folder>`: uji tab rekam di tepi layar MacBook
/// (posisi uji sendiri, pengaturan pemakai tidak disentuh). Laporan + potongan screenshot di <folder>.
enum FloatDockTest {
    @MainActor
    static func run(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        MeetingFloat.persist = false
        let float = MeetingFloat()
        float.setVisible(true)
        Task { @MainActor in
            var lines: [String] = []
            var failed = 0
            func check(_ name: String, _ ok: Bool, _ detail: String = "") {
                if !ok { failed += 1 }
                lines.append("\(ok ? "OK  " : "GAGAL") \(name)\(detail.isEmpty ? "" : " — " + detail)")
            }
            func near(_ a: CGFloat, _ b: CGFloat, _ tol: CGFloat = 1) -> Bool { abs(a - b) <= tol }
            @MainActor func shot(_ name: String) async {
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard let screen = MeetingFloat.homeScreen(), let image = try? await Capturer.capture(screen: screen) else {
                    lines.append("screenshot \(name) gagal"); return
                }
                let f = float.panelFrame.union(float.cancelFrame ?? float.panelFrame)
                let s = screen.backingScaleFactor
                let area = NSRect(x: f.minX - 260, y: f.minY - 40, width: f.width + 520, height: f.height + 80).intersection(screen.frame)
                let crop = CGRect(x: (area.minX - screen.frame.minX) * s, y: (screen.frame.maxY - area.maxY) * s,
                                  width: area.width * s, height: area.height * s)
                guard let part = image.cropping(to: crop),
                      let png = NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:]) else { return }
                try? png.write(to: folder.appendingPathComponent(name))
            }

            guard let screen = MeetingFloat.homeScreen() else { exit(1) }
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let v = screen.visibleFrame
            let area = MeetingFloat.area(on: screen)
            lines.append("layar: \(screen.localizedName) bawaan=\(CGDisplayIsBuiltin(id) != 0) layar-total=\(NSScreen.screens.count) visible=\(NSStringFromRect(v))")
            try? await Task.sleep(nanoseconds: 300_000_000)

            var f = float.panelFrame
            check("1 rata di tepi kanan, tanpa celah", near(f.maxX, v.maxX, 0.01), "maxX=\(f.maxX) tepi=\(v.maxX) tepi-fisik=\(screen.frame.maxX)")
            check("1 tab ramping vertikal", f.width >= 28 && f.width <= 32 && f.height >= 150 && f.height <= 260, "\(Int(f.width))×\(Int(f.height)) pt")
            check("1 sudut bulat hanya sisi dalam (kiri)", float.roundedCorners == [.layerMinXMinYCorner, .layerMinXMaxYCorner])
            check("1 teks atas→bawah", float.textRotation == -90 && float.title == "REKAM MEETING", float.title)
            await shot("1-kanan-diam.png")

            float.simulateMeeting(true)
            float.set(.recording(Date().addingTimeInterval(-754)))
            try? await Task.sleep(nanoseconds: 200_000_000)
            f = float.panelFrame
            check("2 merekam: ● 12:34 BERHENTI, tetap rata kanan", float.title == "12:34 BERHENTI" && near(f.maxX, v.maxX, 0.01), "\(float.title) \(Int(f.width))×\(Int(f.height))")
            if let c = float.cancelFrame {
                check("2 ✕ Batal menempel di bawah tab, rata tepi", near(c.maxX, v.maxX, 0.01) && near(c.maxY, f.minY - 4, 1) && c.width == f.width,
                      NSStringFromRect(c))
            } else {
                check("2 ✕ Batal muncul saat merekam", false)
            }
            await shot("2-kanan-rekam.png")
            float.set(.idle)
            float.simulateMeeting(false)
            check("2 ✕ Batal hilang saat tidak merekam", float.cancelFrame == nil)

            float.simulateDrag(to: NSPoint(x: v.minX + 260, y: v.midY))
            try? await Task.sleep(nanoseconds: 300_000_000)
            f = float.panelFrame
            check("3 dilepas dekat kiri → snap kiri, rata tepi", MeetingFloat.side == .left && near(f.minX, v.minX, 0.01), "minX=\(f.minX)")
            check("3 kiri: teks dibalik (bawah→atas), sudut bulat di kanan",
                  float.textRotation == 90 && float.roundedCorners == [.layerMaxXMinYCorner, .layerMaxXMaxYCorner])
            check("3 tinggi ikut posisi lepas", near(f.minY, v.midY, 2), "y=\(f.minY) dilepas di \(v.midY)")
            await shot("3-kiri-diam.png")

            float.simulateDrag(to: NSPoint(x: v.midX + 300, y: v.maxY + 600))
            try? await Task.sleep(nanoseconds: 300_000_000)
            f = float.panelFrame
            check("4 seret ke luar atas → snap kanan, di bawah pita judul jendela",
                  MeetingFloat.side == .right && near(f.maxX, v.maxX, 0.01) && f.maxY <= v.maxY - MeetingFloat.titleBarBand + 0.5,
                  "maxY=\(f.maxY) batas=\(v.maxY - MeetingFloat.titleBarBand)")
            float.simulateDrag(to: NSPoint(x: v.maxX - 20, y: v.minY - 400))
            try? await Task.sleep(nanoseconds: 300_000_000)
            f = float.panelFrame
            check("5 seret ke bawah → di atas Dock", near(f.minY, area.lowerBound), "y=\(f.minY)")

            MeetingFloat.heightFraction = 7
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            try? await Task.sleep(nanoseconds: 300_000_000)
            f = float.panelFrame
            check("6 layar berubah → tetap di layar MacBook & dalam batas", screen.visibleFrame.contains(f), NSStringFromRect(f))

            check("7 gerak 3 pt = klik", !MeetingFloat.isDrag(from: .zero, to: NSPoint(x: 3, y: 2)))
            check("7 gerak 6 pt = seret", MeetingFloat.isDrag(from: .zero, to: NSPoint(x: 6, y: 0)))
            check("8 selalu di atas + semua Spaces + layar penuh",
                  float.level.rawValue >= NSWindow.Level.floating.rawValue && float.behavior.contains(.canJoinAllSpaces) && float.behavior.contains(.fullScreenAuxiliary))

            lines.insert(failed == 0 ? "OK semua lolos" : "GAGAL \(failed)", at: 0)
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("tes-tepi.txt"), atomically: true, encoding: .utf8)
            exit(failed == 0 ? 0 : 1)
        }
    }
}

/// `--meeting-cancel-test <folder>`: rekam meeting + layar 3 dtk (tanpa mic, tanpa memutar suara), batalkan,
/// cek folder pindah ke Trash utuh, lalu hapus salinan uji itu dari Trash. Laporan di <folder>.txt.
/// `--cancel-dialog-snapshot <out.png>`: tampilkan dialog konfirmasi batal sebentar dan simpan screenshot-nya.
enum MeetingCancelTest {
    @MainActor
    static func run(folder: URL) {
        Task { @MainActor in
            var lines: [String] = []
            let rec = MeetingRecorder()
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await rec.start(folder: folder, useMic: false, recordScreen: true)
                try await Task.sleep(nanoseconds: 3_000_000_000)
                let before = (try? FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()) ?? []
                guard let trashed = try await rec.discard() else { throw RecorderError.writerFailed("discard nil") }
                let after = (try? FileManager.default.contentsOfDirectory(atPath: trashed.path).sorted()) ?? []
                let gone = !FileManager.default.fileExists(atPath: folder.path)
                let ok = gone && !rec.isRecording && after.contains(Meeting.screenFile) && after.contains(Meeting.othersFile)
                lines.append(ok ? "OK batal" : "GAGAL batal")
                lines.append("sebelum batal: \(before.joined(separator: ", "))")
                lines.append("folder asal hilang=\(gone) masih merekam=\(rec.isRecording) transkrip/rangkuman dibuat=\(after.contains("transkrip.md") || after.contains("rangkuman.md"))")
                lines.append("di Trash: \(trashed.path) → \(after.joined(separator: ", "))")
                try FileManager.default.removeItem(at: trashed)
                lines.append("salinan uji di Trash dibersihkan")
            } catch {
                lines.append("ERROR \(error.localizedDescription)")
            }
            try? lines.joined(separator: "\n").write(toFile: folder.path + ".txt", atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    @MainActor
    static func dialogSnapshot(out: URL) {
        let alert = MeetingCancel.alert()
        // Dialog modal sungguhan (seperti di aplikasi); difoto dari dalam modal lalu ditutup otomatis.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            var report = "ERROR"
            let window = alert.window
            if let screen = window.screen ?? NSScreen.main, let image = try? await Capturer.capture(screen: screen) {
                let s = screen.backingScaleFactor
                let f = window.frame.insetBy(dx: -24, dy: -24).intersection(screen.frame)
                let crop = CGRect(x: (f.minX - screen.frame.minX) * s, y: (screen.frame.maxY - f.maxY) * s, width: f.width * s, height: f.height * s)
                if let part = image.cropping(to: crop), let png = NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:]) {
                    try? png.write(to: out)
                    let buttons = alert.buttons.map { "\($0.title)\($0.hasDestructiveAction ? "(merah)" : "")\($0.keyEquivalent == "\r" ? "(Enter)" : "")" }
                    report = "OK " + buttons.joined(separator: " | ") + " default=\(window.defaultButtonCell?.title ?? "-")"
                }
            }
            try? report.write(toFile: out.path + ".txt", atomically: true, encoding: .utf8)
            NSApp.abortModal()
        }
        NSApp.activate(ignoringOtherApps: true)
        _ = alert.runModal()
        exit(0)
    }
}

/// `--mic-hold <detik>`: buka input mic (tanpa menyimpan/memutar apa pun) lalu keluar. Dipakai uji Penjaga Mic
/// sebagai "aplikasi lain" yang memakai mic. Tanpa izin Mikrofon: langsung keluar (tidak memicu dialog izin).
/// `--mic-guard-test <folder>`: Penjaga Mic mendeteksi helper di atas, screenshot satu layar penuh, laporan tes-mic.txt.
enum MicGuardTest {
    static func hold(seconds: Double) -> Never {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { exit(2) }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        input.installTap(onBus: 0, bufferSize: 2048, format: input.outputFormat(forBus: 0)) { _, _ in }
        do { try engine.start() } catch { exit(3) }
        Thread.sleep(forTimeInterval: seconds)
        engine.stop()
        exit(0)
    }

    @MainActor
    static func run(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { @MainActor in
            var lines: [String] = []
            var failed = 0
            func check(_ name: String, _ ok: Bool, _ detail: String = "") {
                if !ok { failed += 1 }
                lines.append("\(ok ? "OK  " : "GAGAL") \(name)\(detail.isEmpty ? "" : " — " + detail)")
            }
            func wait(_ limit: Double, _ done: () -> Bool) async -> Double {
                let t0 = Date()
                while !done(), Date().timeIntervalSince(t0) < limit { try? await Task.sleep(nanoseconds: 50_000_000) }
                return Date().timeIntervalSince(t0)
            }
            func helper(_ seconds: Int) -> Process {
                let p = Process()
                p.executableURL = Bundle.main.executableURL
                p.arguments = ["--mic-hold", "\(seconds)"]
                try? p.run()
                return p
            }
            lines.append("Penjaga Mic menyala=\(MicGuardSettings.enabled) mode-pemakai=\(MicGuardSettings.mode.rawValue) mic.izin=\(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)")

            // A. "Selalu saat mic terbuka".
            let a = MicGuard()
            a.modeOverride = .selalu
            a.start()
            try? await Task.sleep(nanoseconds: 400_000_000)
            lines.append("perangkat input: \(a.deviceName); awal dibuka: \(a.users.isEmpty ? "-" : a.users.joined(separator: ", "))")
            let baseline = a.userPIDs
            check("A0 awal: cahaya & meter hanya kalau sudah ada pemakai lain", a.isShowing == !baseline.isEmpty && a.meterRunning == !baseline.isEmpty,
                  "pemakai awal: \(baseline.count)")
            let h1 = helper(4)
            let t1 = await wait(4) { a.userPIDs.contains(h1.processIdentifier) && a.isShowing }
            check("A1 aplikasi lain buka mic → terdeteksi + cahaya + nama", a.userPIDs.contains(h1.processIdentifier) && a.isShowing,
                  String(format: "%.2fs, %@", t1, a.users.joined(separator: ", ")))
            check("A1 meter hidup setelah aplikasi lain membuka mic", a.meterRunning)
            let off1 = await wait(8) { !h1.isRunning && !a.userPIDs.contains(h1.processIdentifier) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            check("A2 helper tutup → hilang dari daftar; meter/cahaya hanya bertahan kalau pemakai lain masih ada",
                  !a.userPIDs.contains(h1.processIdentifier) && a.meterRunning == !a.userPIDs.isEmpty && a.isShowing == !a.userPIDs.isEmpty,
                  String(format: "%.1fs, sisa: %@", off1, a.users.isEmpty ? "-" : a.users.joined(separator: ", ")))
            a.stop()

            // B. "Hanya saat ada suara" (bawaan): mic terbuka tapi sepi (Discord di-mute) = tanpa cahaya.
            let b = MicGuard()
            b.modeOverride = .suara
            b.voiceHold = 2
            b.start()
            let h2 = helper(9)
            _ = await wait(4) { b.userPIDs.contains(h2.processIdentifier) }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            check("B1 mic terbuka tapi sepi → tanpa cahaya", !b.users.isEmpty && !b.isShowing,
                  String(format: "dibuka: %@, level ruang %.2f (ambang %.2f)", b.users.joined(separator: ", "), b.level, MicGuard.voiceThreshold))
            b.simulateLevel(0.8)
            let t2 = await wait(1) { b.isShowing }
            check("B2 ada suara masuk → cahaya muncul", b.isShowing, String(format: "%.2fs", t2))
            b.simulateLevel(0.05)
            let t3 = await wait(4) { !b.isShowing }
            check("B3 sepi lagi → cahaya hilang setelah jeda (uji 2 dtk, aslinya 10 dtk)", !b.isShowing && h2.isRunning, String(format: "%.1fs", t3))
            _ = await wait(10) { !h2.isRunning && !b.userPIDs.contains(h2.processIdentifier) }
            try? await Task.sleep(nanoseconds: 400_000_000)
            check("B4 helper tutup → meter hanya hidup kalau pemakai lain masih ada", b.meterRunning == !b.userPIDs.isEmpty,
                  "sisa: \(b.users.isEmpty ? "-" : b.users.joined(separator: ", "))")
            b.stop()

            check("C skala level: derau ruangan = redup, bicara (+30 dB) = terang",
                  MicLevelMeter.level(above: 3) == 0 && MicLevelMeter.level(above: 30) == 1 && MicLevelMeter.level(above: 19) > 0.4)
            lines.insert(failed == 0 ? "OK semua lolos" : "GAGAL \(failed)", at: 0)
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("tes-mic.txt"), atomically: true, encoding: .utf8)
            exit(failed == 0 ? 0 : 1)
        }
    }
}

/// `--mic-discord-test <folder>`: Penjaga Mic mengikuti status Discord dari Touchbar Claude.
/// Status disimulasikan lewat siaran uji (nama & file sendiri), mute Discord asli tidak disentuh.
enum MicDiscordTest {
    @MainActor
    static func run(folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { @MainActor in
            var lines: [String] = []
            var failed = 0
            func check(_ name: String, _ ok: Bool, _ detail: String = "") {
                if !ok { failed += 1 }
                lines.append("\(ok ? "OK  " : "GAGAL") \(name)\(detail.isEmpty ? "" : " — " + detail)")
            }
            func wait(_ limit: Double, _ done: () -> Bool) async {
                let t0 = Date()
                while !done(), Date().timeIntervalSince(t0) < limit { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
            let testName = Notification.Name("com.touchbarclaude.discordMic.jepret-test")
            let testFile = folder.appendingPathComponent("discord-mic.json")
            func post(_ state: DiscordMicStatus.State, age: TimeInterval = 0) {
                DistributedNotificationCenter.default().postNotificationName(testName, object: nil,
                    userInfo: ["state": state.rawValue, "time": Date().timeIntervalSince1970 - age], deliverImmediately: true)
            }

            // 1. Siaran asli dari Touchbar Claude sampai ke Jepret (hanya dibaca).
            let live = MicGuard()
            live.discordFile = folder.appendingPathComponent("tidak-ada.json")
            live.start()
            await wait(7) { live.discord != nil }
            check("1 siaran asli Touchbar Claude diterima", live.discord?.fresh == true, live.discordLine)
            live.stop()

            // 2. Simulasi.
            let g = MicGuard()
            g.discordNotification = testName
            g.discordFile = testFile
            g.modeOverride = .suara
            g.voiceHold = 2
            g.ignoredBundles = [Bundle.main.bundleIdentifier ?? "local.calvinananda.jepret"]
            g.start()
            try? await Task.sleep(nanoseconds: 400_000_000)
            lines.append("pemakai mic (CoreAudio): \(g.users.isEmpty ? "-" : g.users.joined(separator: ", ")); Discord buka mic=\(g.discordOpen)")

            post(.micOn)
            await wait(2) { g.isShowing }
            check("2 MIC ON → cahaya menyala walau diam", g.isShowing && g.level < MicGuard.voiceThreshold, g.discordLine)
            post(.muted)
            await wait(2) { !g.isShowing }
            check("3 MUTE → cahaya mati", !g.isShowing, g.discordLine)
            g.simulateLevel(0.9)
            try? await Task.sleep(nanoseconds: 500_000_000)
            check("3 MUTE + ada suara → tetap mati", !g.isShowing || g.fallbackOpen,
                  g.fallbackOpen ? "aplikasi lain juga memakai mic (dinilai terpisah)" : "")
            post(.notInVoice)
            try? await Task.sleep(nanoseconds: 500_000_000)
            check("4 tidak di voice → cahaya mati", !g.isShowing || g.fallbackOpen)
            post(.micOn)
            await wait(2) { g.isShowing }
            check("5 MUTE → MIC ON lagi → menyala", g.isShowing)

            // 6. Data basi (Touchbar mati): kembali ke logika suara.
            post(.micOn, age: 20)
            await wait(2) { !g.isShowing }
            g.simulateLevel(0.05)
            try? await Task.sleep(nanoseconds: 300_000_000)
            if g.discordOpen {
                check("6 status basi + sepi → mati (logika suara)", !g.isShowing, g.discordLine)
                g.simulateLevel(0.9)
                await wait(1) { g.isShowing }
                check("6 status basi + ada suara → menyala", g.isShowing)
                g.simulateLevel(0.05)
                await wait(4) { !g.isShowing }
            } else {
                check("6 status basi → MIC ON lama tidak dipakai", !g.isShowing, "Discord sedang tidak membuka mic, uji suara dilewati")
            }

            // 7. Cadangan file (tanpa notifikasi).
            let json = ["state": "micOn", "time": Date().timeIntervalSince1970] as [String: Any]
            try? JSONSerialization.data(withJSONObject: json).write(to: testFile)
            let h = MicGuard()
            h.discordNotification = Notification.Name("com.touchbarclaude.discordMic.kosong")
            h.discordFile = testFile
            h.modeOverride = .suara
            h.ignoredBundles = g.ignoredBundles
            h.start()
            await wait(2) { h.isShowing }
            check("7 cadangan file MIC ON terbaca → menyala", h.isShowing, h.discordLine)
            h.stop()
            g.stop()

            lines.insert(failed == 0 ? "OK semua lolos" : "GAGAL \(failed)", at: 0)
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("tes-discord.txt"), atomically: true, encoding: .utf8)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
