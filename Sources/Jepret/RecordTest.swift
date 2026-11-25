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
