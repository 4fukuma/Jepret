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
        return true
    }

    private static func fail(_ msg: String) -> Bool {
        FileHandle.standardError.write(Data("SELFTEST GAGAL: \(msg)\n".utf8))
        return false
    }
}
