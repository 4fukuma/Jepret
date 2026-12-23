import AppKit
import AVFoundation

/// `open -n -W Jepret.app --args --facecam-test <folder>`
/// Tampilkan gelembung kamera, rekam area 2,5 dtk seperti rekaman asli (jendela Jepret dikecualikan
/// kecuali gelembung), lalu rekam sekali lagi TANPA pengecualian sebagai pembanding.
/// Cek di frame video: cincin putih gelembung ada di rekaman 1 dan tidak ada di rekaman 2.
/// Hasil: <folder>/tes-kamera.txt + frame-dengan.png + frame-tanpa.png.
enum FaceCamTest {
    @MainActor
    static func run(folder: String) {
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let screen = NSScreen.main!
        let local = NSRect(x: 80, y: 80, width: 720, height: 450)
        let area = local.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)

        Task { @MainActor in
            var lines: [String] = []
            lines.append("Izin kamera: \(authLabel())")
            FaceCam.shared.show(in: area)
            try? await Task.sleep(nanoseconds: 3_000_000_000)   // kamera butuh waktu menyala
            lines.append("Kamera jalan: \(FaceCam.shared.cameraRunning ? "ya" : "tidak")")
            guard let bubble = FaceCam.shared.frame, let id = FaceCam.shared.windowID else {
                lines.append("GAGAL gelembung tidak tampil")
                finish(lines, dir)
                return
            }
            lines.append(String(format: "Gelembung %.0fx%.0f di (%.0f,%.0f) relatif area", bubble.width, bubble.height,
                                bubble.minX - area.minX, bubble.minY - area.minY))

            var ok = true
            for (name, include) in [("dengan", [id]), ("tanpa", [CGWindowID]())] {
                let url = dir.appendingPathComponent("rekam-\(name).mp4")
                let recorder = Recorder()
                do {
                    try await recorder.start(screen: screen, rect: local, quality: .standar, audio: .none,
                                             outputURL: url, showBorder: false, excludeSelf: true, fps: 30,
                                             includeWindows: include)
                    try await Task.sleep(nanoseconds: 2_500_000_000)
                    guard let out = await recorder.stop() else { throw RecorderError.writerFailed("tidak ada file") }
                    let image = try await frame(of: out, at: 1.5)
                    save(image, to: dir.appendingPathComponent("frame-\(name).png"))
                    let (ringWhite, innerStd) = measure(image, bubble: bubble, area: area)
                    lines.append(String(format: "%@ pengecualian: cincin putih %.0f%%, variasi isi %.1f", name, ringWhite * 100, innerStd))
                    if name == "dengan", ringWhite < 0.8 { ok = false; lines.append("  ✗ gelembung TIDAK terekam") }
                    if name == "tanpa", ringWhite >= 0.8 { ok = false; lines.append("  ✗ pembanding: cincin tetap terlihat (cek tidak valid)") }
                } catch {
                    ok = false
                    lines.append("GAGAL \(name): \(error.localizedDescription)")
                }
            }
            FaceCam.shared.hide()
            lines.insert(ok ? "OK gelembung kamera ikut terekam" : "GAGAL lihat rincian", at: 0)
            finish(lines, dir)
        }
    }

    private static func authLabel() -> String {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return "diizinkan"
        case .denied: return "ditolak"
        case .restricted: return "dibatasi"
        case .notDetermined: return "belum ditanya"
        @unknown default: return "?"
        }
    }

    @MainActor
    private static func finish(_ lines: [String], _ dir: URL) {
        try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("tes-kamera.txt"), atomically: true, encoding: .utf8)
        exit(0)
    }

    private static func frame(of url: URL, at seconds: Double) async throws -> CGImage {
        let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        gen.appliesPreferredTrackTransform = true
        gen.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        gen.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        return try await gen.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    private static func save(_ image: CGImage, to url: URL) {
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    /// Persentase titik cincin yang putih, dan simpangan baku kecerahan di dalam lingkaran (isi kamera).
    private static func measure(_ image: CGImage, bubble: NSRect, area: NSRect) -> (Double, Double) {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sx = Double(w) / area.width, sy = Double(h) / area.height
        let cx = (bubble.midX - area.minX) * sx
        let cy = (area.maxY - bubble.midY) * sy           // baris dari atas
        let r = (bubble.width / 2 - 1.5) * sx
        func pixel(_ x: Double, _ y: Double) -> (Int, Int, Int)? {
            let ix = Int(x.rounded()), iy = Int(y.rounded())
            guard ix >= 0, iy >= 0, ix < w, iy < h else { return nil }
            let i = (iy * w + ix) * 4
            return (Int(px[i]), Int(px[i + 1]), Int(px[i + 2]))
        }
        var white = 0, total = 0
        for k in 0..<72 {
            let a = Double(k) / 72 * 2 * .pi
            guard let p = pixel(cx + r * cos(a), cy + r * sin(a)) else { continue }
            total += 1
            if p.0 > 200, p.1 > 200, p.2 > 200 { white += 1 }
        }
        var values: [Double] = []
        let inner = r * 0.6
        var y = -inner
        while y <= inner {
            var x = -inner
            while x <= inner {
                if x * x + y * y <= inner * inner, let p = pixel(cx + x, cy + y) {
                    values.append(Double(p.0 + p.1 + p.2) / 3)
                }
                x += 4
            }
            y += 4
        }
        let mean = values.reduce(0, +) / Double(max(values.count, 1))
        let std = (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(max(values.count, 1))).squareRoot()
        return (total == 0 ? 0 : Double(white) / Double(total), std)
    }
}
