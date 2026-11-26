import AppKit

/// Uji render tanpa layar: gambar sintetis → seleksi → semua jenis anotasi → PNG.
enum SelfTest {
    @MainActor
    static func run(outputPath: String) -> Bool {
        let size = NSSize(width: 400, height: 250), scale: CGFloat = 2
        let pxW = Int(size.width * scale), pxH = Int(size.height * scale)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return fail("konteks gagal") }
        // Kiri biru, kanan abu-abu terang: memudahkan cek potongan.
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pxW / 2, height: pxH))
        ctx.setFillColor(CGColor(gray: 0.92, alpha: 1))
        ctx.fill(CGRect(x: pxW / 2, y: 0, width: pxW / 2, height: pxH))
        guard let base = ctx.makeImage() else { return fail("gambar dasar gagal") }

        let view = OverlayView(frame: NSRect(origin: .zero, size: size), image: base, scale: scale)
        view.selection = NSRect(x: 100, y: 50, width: 250, height: 150)
        let red = NSColor.systemRed
        view.annotations = [
            Annotation(tool: .pen, points: [CGPoint(x: 110, y: 60), CGPoint(x: 130, y: 90), CGPoint(x: 150, y: 70)], color: red, width: 3),
            Annotation(tool: .line, points: [CGPoint(x: 110, y: 190), CGPoint(x: 200, y: 190)], color: .systemGreen, width: 4),
            Annotation(tool: .arrow, points: [CGPoint(x: 160, y: 80), CGPoint(x: 300, y: 170)], color: red, width: 3),
            Annotation(tool: .rect, points: [CGPoint(x: 260, y: 60), CGPoint(x: 340, y: 120)], color: .systemBlue, width: 3),
            Annotation(tool: .marker, points: [CGPoint(x: 210, y: 140), CGPoint(x: 330, y: 140)], color: .systemYellow, width: 3),
            {
                var t = Annotation(tool: .text, points: [CGPoint(x: 205, y: 95)], color: red, width: 3)
                t.text = "Jepret ✓"
                t.textRect = NSRect(x: 205, y: 75, width: 200, height: 45)
                return t
            }(),
        ]

        guard let out = view.renderSelection() else { return fail("render gagal") }
        guard out.width == 500, out.height == 300 else { return fail("ukuran \(out.width)x\(out.height), harusnya 500x300") }

        // Piksel kiri-bawah area (x=100pt) masih di bagian biru; kanan-atas di abu-abu.
        let rep = NSBitmapImageRep(cgImage: out)
        guard let left = rep.colorAt(x: 5, y: 295), let right = rep.colorAt(x: 495, y: 5) else { return fail("baca piksel gagal") }
        guard left.blueComponent > 0.7, left.redComponent < 0.4 else { return fail("potongan kiri bukan biru: \(left)") }
        guard right.redComponent > 0.8, right.blueComponent > 0.8 else { return fail("potongan kanan bukan abu: \(right)") }

        guard let data = Output.png(out, pointSize: NSSize(width: 250, height: 150)) else { return fail("PNG gagal") }
        do { try data.write(to: URL(fileURLWithPath: outputPath)) } catch { return fail("tulis gagal: \(error)") }
        print("SELFTEST OK \(out.width)x\(out.height) → \(outputPath)")
        return sensorTest(outputBase: (outputPath as NSString).deletingPathExtension)
    }

    /// Uji Sensor: gambar sintetis berisi data palsu → blur / mozaik / kotak → OCR hasil tidak boleh
    /// menemukan string asli, label di luar sensor tetap terbaca, preview = hasil render.
    @MainActor
    static func sensorTest(outputBase: String) -> Bool {
        let size = NSSize(width: 520, height: 230), scale: CGFloat = 2
        let lines: [(String, String)] = [
            ("Nama", "Budi Santoso"),
            ("Email", "budi.santoso@contoh.co.id"),
            ("NIK", "3174051203990004"),
            ("Telepon", "0812 3456 7890"),
            ("Perusahaan", "PT Sinar Maju Sejahtera"),
        ]
        let secrets = ["santoso", "contoh", "3174051203990004", "317405", "1203990004", "3456", "7890", "sinar", "sejahtera"]

        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        let labelFont = NSFont.systemFont(ofSize: 15, weight: .regular)
        let valueFont = NSFont.systemFont(ofSize: 16, weight: .semibold)
        var valueRects: [NSRect] = []
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(white: 0.98, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        for (i, (label, value)) in lines.enumerated() {
            let y = size.height - 40 - CGFloat(i) * 40
            (label + ":" as NSString).draw(at: NSPoint(x: 24, y: y), withAttributes: [.font: labelFont, .foregroundColor: NSColor(white: 0.35, alpha: 1)])
            let attrs: [NSAttributedString.Key: Any] = [.font: valueFont, .foregroundColor: NSColor(white: 0.08, alpha: 1)]
            (value as NSString).draw(at: NSPoint(x: 150, y: y), withAttributes: attrs)
            let vs = (value as NSString).size(withAttributes: attrs)
            valueRects.append(NSRect(x: 150, y: y, width: vs.width, height: vs.height).insetBy(dx: -6, dy: -4).integral)
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let base = rep.cgImage else { return fail("sensor: gambar dasar gagal") }

        let all = NSRect(origin: .zero, size: size)
        func ocr(_ img: CGImage) -> String { SensitiveText.strings(in: img).joined(separator: " | ").lowercased() }
        func save(_ img: CGImage, _ suffix: String) -> String {
            let path = "\(outputBase)-\(suffix).png"
            if let data = Output.png(img, pointSize: size) { try? data.write(to: URL(fileURLWithPath: path)) }
            return path
        }

        // 1. Kewajaran: OCR membaca gambar asli, dan Sensor otomatis menemukan email/NIK/telepon.
        let original = ocr(base)
        _ = save(base, "asli")
        guard original.contains("budi.santoso@contoh.co.id"), original.contains("3174051203990004") else {
            return fail("sensor: OCR gambar asli tidak terbaca (\(original))")
        }
        let auto = SensitiveText.detect(in: base)
        guard auto.count >= 3 else { return fail("sensor otomatis hanya menemukan \(auto.count) kotak, harusnya ≥3") }
        print("SENSOR OTOMATIS OK: \(auto.count) kotak (email, NIK, telepon)")

        for style in SensorStyle.allCases {
            let view = OverlayView(frame: all, image: base, scale: scale)
            view.selection = all
            view.annotations = valueRects.map {
                Annotation(tool: .sensor, points: [$0.origin, CGPoint(x: $0.maxX, y: $0.maxY)], color: .black, width: 3, sensorStyle: style)
            }
            guard let out = view.renderSelection() else { return fail("sensor \(style): render gagal") }
            let text = ocr(out)
            let path = save(out, style.rawValue)
            if let leak = secrets.first(where: { text.contains($0) }) {
                return fail("sensor \(style): teks asli masih terbaca '\(leak)' → \(text)")
            }
            guard text.contains("email"), text.contains("nik") else {
                return fail("sensor \(style): label di luar sensor ikut hilang → \(text)")
            }

            // Tidak transparan / tepi gelap: piksel tengah & dekat tepi kiri area NIK buram terang, alpha penuh.
            let bmp = NSBitmapImageRep(cgImage: out)
            let r = valueRects[2]
            let px = { (x: CGFloat, y: CGFloat) in bmp.colorAt(x: Int(x * scale), y: Int((size.height - y) * scale))! }
            for (x, y) in [(r.midX, r.midY), (r.minX + 1.5, r.midY), (r.maxX - 1.5, r.midY)] {
                let c = px(x, y)
                guard c.alphaComponent > 0.99 else { return fail("sensor \(style): piksel transparan di (\(x),\(y))") }
            }
            // Piksel tepat di luar sensor tidak berubah (efek tidak bocor).
            let outside = px(r.minX - 2, r.midY), before = NSBitmapImageRep(cgImage: base).colorAt(x: Int((r.minX - 2) * scale), y: Int((size.height - r.midY) * scale))!
            guard abs(outside.redComponent - before.redComponent) < 0.02 else { return fail("sensor \(style): efek bocor ke luar area") }
            if style == .solid {
                guard px(r.midX, r.midY).redComponent < 0.05 else { return fail("sensor kotak: tengah bukan hitam") }
            }

            // Preview di layar (2x) = hasil salin/simpan.
            let screen = view.bitmapImageRepForCachingDisplay(in: all)!
            view.cacheDisplay(in: all, to: screen)
            if screen.pixelsWide == bmp.pixelsWide {
                let sx = Int(r.midX * scale), sy = Int((size.height - r.midY) * scale)
                let a = screen.colorAt(x: sx, y: sy)!.usingColorSpace(.sRGB)!, b = bmp.colorAt(x: sx, y: sy)!.usingColorSpace(.sRGB)!
                guard abs(a.redComponent - b.redComponent) < 0.03, abs(a.greenComponent - b.greenComponent) < 0.03 else {
                    return fail("sensor \(style): preview beda dengan hasil (\(a) vs \(b))")
                }
            }
            print("SENSOR \(style.label.uppercased()) OK: OCR hasil = \"\(text)\" → \(path)")
        }
        return true
    }

    private static func fail(_ msg: String) -> Bool {
        FileHandle.standardError.write(Data("SELFTEST GAGAL: \(msg)\n".utf8))
        return false
    }
}
