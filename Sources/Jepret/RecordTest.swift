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

/// `open -n -W Jepret.app --args --meeting-screen-test <folder> <detik> [slide|gerak] [detik-siaga]`
/// Rekam meeting (suara Mac saja, tanpa mic, tanpa memutar suara) + layar penuh dengan jendela uji
/// di depan, lalu tulis ringkasan ke <folder>/tes-layar.txt.
/// slide = ganti slide tiap 3 detik (uji gambar kunci "layar berubah"), gerak = teks bergulir terus (ukuran terburuk).
enum MeetingScreenTest {
    static let slides = [
        ("Omzet November", "Rp 120.000.000 · naik 18% dari Oktober", NSColor(red: 0.05, green: 0.42, blue: 0.36, alpha: 1)),
        ("Target Desember", "500 order per hari · fokus Shopee & TikTok", NSColor(red: 0.13, green: 0.26, blue: 0.62, alpha: 1)),
        ("Masalah ongkir", "Ongkir Jawa Timur naik 12% sejak 1 Desember", NSColor(red: 0.62, green: 0.2, blue: 0.12, alpha: 1)),
        ("Keputusan", "Promo gratis ongkir mulai 20 Desember", NSColor(red: 0.35, green: 0.18, blue: 0.55, alpha: 1)),
    ]

    @MainActor
    static func run(folder: URL, seconds: Double, moving: Bool, standby: Double) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let screen = NSScreen.screens.first else { exit(1) }
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = .statusBar
        let slide = SlideView(frame: NSRect(origin: .zero, size: screen.frame.size))
        let mover = RecordTest.MovingView(frame: NSRect(origin: .zero, size: screen.frame.size))
        window.contentView = moving ? mover : slide
        window.orderFrontRegardless()
        let began = Date()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated {
                if moving { mover.tick += 1; mover.needsDisplay = true; return }
                let i = Int(Date().timeIntervalSince(began) / 3) % slides.count
                if i != slide.index { slide.index = i; slide.needsDisplay = true }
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
                if let e = rec.screenError { throw e }
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                _ = await rec.stop()
                timer.invalidate()
                window.orderOut(nil)

                let video = folder.appendingPathComponent(Meeting.screenFile)
                let bytes = (try FileManager.default.attributesOfItem(atPath: video.path)[.size] as? NSNumber)?.doubleValue ?? 0
                let asset = AVURLAsset(url: video)
                let duration = try await asset.load(.duration).seconds
                let track = try await asset.loadTracks(withMediaType: .video).first
                let size = try await track?.load(.naturalSize) ?? .zero
                let codec = (try await track?.load(.formatDescriptions).first).map { CMFormatDescriptionGetMediaSubType($0) } ?? 0
                let fourcc = String(bytes: withUnsafeBytes(of: codec.bigEndian) { Array($0) }, encoding: .ascii) ?? "?"
                let mb = bytes / 1_048_576
                lines.append(String(format: "OK layar.mp4 %@ %.0fx%.0f durasi=%.1fs ukuran=%.2fMB => %.1f MB/menit",
                                    fourcc, size.width, size.height, duration, mb, mb / max(duration, 0.1) * 60))
                let info = ScreenInfo.load(folder: folder)
                lines.append(String(format: "suara mulai %.2fs sebelum layar (pre-record %.0fs)", info?.audioLead ?? -1, standby))
                lines.append("gambar kunci=\(info?.frames.count ?? 0): " + (info?.frames ?? []).map { "\($0.file)@\($0.seconds)s(\($0.reason))" }.joined(separator: ", "))
                if let first = info?.frames.first,
                   let img = NSImage(contentsOf: folder.appendingPathComponent(Meeting.framesDir).appendingPathComponent(first.file)),
                   let rep = img.representations.first {
                    let kb = ((try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(Meeting.framesDir).appendingPathComponent(first.file).path)[.size] as? Int) ?? 0) / 1024
                    lines.append("gambar pertama \(rep.pixelsWide)x\(rep.pixelsHigh) \(kb)KB")
                }
                for name in [Meeting.othersFile, Meeting.mineFile] {
                    guard let f = try? AVAudioFile(forReading: folder.appendingPathComponent(name)) else { lines.append("\(name): tidak ada"); continue }
                    lines.append(String(format: "%@: durasi=%.1fs", name, Double(f.length) / f.fileFormat.sampleRate))
                }
            } catch {
                lines.append("ERROR \(error.localizedDescription)")
            }
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("tes-layar.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    final class SlideView: NSView {
        var index = 0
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
        }
    }
}
