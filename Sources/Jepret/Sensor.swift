import AppKit
import CoreImage
import Vision

/// Gaya alat Sensor. Pilihan terakhir disimpan di UserDefaults.
enum SensorStyle: String, CaseIterable {
    case blur, mosaic, solid

    var label: String {
        switch self {
        case .blur: return "Blur"
        case .mosaic: return "Mozaik halus"
        case .solid: return "Kotak solid"
        }
    }

    var symbol: String {
        switch self {
        case .blur: return "drop.fill"
        case .mosaic: return "square.grid.3x3.fill"
        case .solid: return "rectangle.fill"
        }
    }

    var next: SensorStyle {
        let all = SensorStyle.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    private static let key = "sensorStyle"
    static var saved: SensorStyle {
        get { UserDefaults.standard.string(forKey: key).flatMap(SensorStyle.init(rawValue:)) ?? .blur }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }
}

/// Merender area sensor dari piksel gambar asli. Preview dan hasil salin/simpan memakai
/// CGImage yang sama, jadi hasilnya identik dan teks aslinya tidak ikut tersimpan.
final class SensorRenderer {
    let image: CGImage
    let scale: CGFloat
    private let source: CIImage
    private let context: CIContext
    private let colorSpace: CGColorSpace
    private var cache: [String: CGImage] = [:]

    static let cornerRadius: CGFloat = 3

    init(image: CGImage, scale: CGFloat) {
        self.image = image
        self.scale = scale
        self.source = CIImage(cgImage: image)
        self.colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        self.context = CIContext(options: [.cacheIntermediates: false])
    }

    /// Kotak piksel (asal kiri-bawah, sama dengan koordinat view) untuk area dalam point.
    func pixelRect(for rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    /// Gambar hasil efek untuk area `rect` (point). nil untuk kotak solid atau area kosong.
    func effectImage(for rect: CGRect, style: SensorStyle) -> CGImage? {
        guard style != .solid else { return nil }
        let pr = pixelRect(for: rect)
        guard pr.width >= 1, pr.height >= 1 else { return nil }
        let key = "\(style.rawValue)|\(Int(pr.minX)),\(Int(pr.minY)),\(Int(pr.width)),\(Int(pr.height))"
        if let hit = cache[key] { return hit }

        // Clamp tepi: blur tidak menarik warna transparan/gelap dari luar area.
        let region = source.cropped(to: pr).clampedToExtent()
        let shortSide = min(pr.width, pr.height)
        let origin = CIVector(x: pr.minX, y: pr.minY)
        let output: CIImage
        switch style {
        case .blur:
            // Pixelate kecil dulu supaya detail huruf benar-benar hilang (tidak bisa di-deblur),
            // lalu Gaussian besar supaya tampil halus.
            let radius = min(60 * scale, max(10 * scale, shortSide * 0.35))
            output = region
                .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: radius * 0.5, kCIInputCenterKey: origin])
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
        case .mosaic:
            // Blok proporsional ukuran area, disesuaikan supaya pas dengan lebar (tidak ada blok terpotong di kanan).
            let target = min(40 * scale, max(6 * scale, shortSide / 3))
            let count = max(1, (pr.width / target).rounded())
            let block = pr.width / count
            output = region
                .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block, kCIInputCenterKey: origin])
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: block * 0.18])
        case .solid:
            return nil
        }
        guard let cg = context.createCGImage(output.cropped(to: pr), from: pr, format: .RGBA8, colorSpace: colorSpace)
        else { return nil }
        if cache.count > 64 { cache.removeAll() }
        cache[key] = cg
        return cg
    }

    /// Menggambar sensor ke NSGraphicsContext aktif (view di layar, atau konteks render penuh).
    func draw(_ a: Annotation) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = a.rect
        guard rect.width >= 1, rect.height >= 1 else { return }
        let radius = a.sensorStyle == .solid ? 4 : SensorRenderer.cornerRadius
        let r = min(radius, rect.width / 2, rect.height / 2)
        let shape = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)

        ctx.saveGState()
        ctx.setShouldAntialias(true)
        if a.sensorStyle == .solid {
            ctx.addPath(shape)
            ctx.setFillColor(a.color.usingColorSpace(.sRGB)?.cgColor ?? a.color.cgColor)
            ctx.fillPath()
        } else if let img = effectImage(for: rect, style: a.sensorStyle) {
            let pr = pixelRect(for: rect)
            let dest = CGRect(x: pr.minX / scale, y: pr.minY / scale, width: pr.width / scale, height: pr.height / scale)
            ctx.addPath(shape)
            ctx.clip()
            ctx.interpolationQuality = .high
            ctx.draw(img, in: dest)
        }
        ctx.restoreGState()
    }
}

/// Deteksi teks sensitif dengan Vision OCR: email, nomor telepon, angka panjang (≥8 digit).
enum SensitiveText {
    private static let email = try! NSRegularExpression(pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}")
    private static let number = try! NSRegularExpression(pattern: "\\+?\\d[\\d .\\-]{6,}\\d")

    static func recognize(_ image: CGImage) -> [VNRecognizedText] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["id-ID", "en-US"]
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([req])
        return (req.results ?? []).compactMap { $0.topCandidates(1).first }
    }

    /// Semua teks yang terbaca (untuk uji).
    static func strings(in image: CGImage) -> [String] {
        recognize(image).map(\.string)
    }

    /// Kotak ternormalisasi (0–1, asal kiri-bawah) untuk tiap bagian sensitif.
    static func detect(in image: CGImage) -> [CGRect] {
        var boxes: [CGRect] = []
        for text in recognize(image) {
            let s = text.string
            let ns = s as NSString
            let full = NSRange(location: 0, length: ns.length)
            var ranges = email.matches(in: s, range: full).map(\.range)
            for m in number.matches(in: s, range: full) {
                let digits = ns.substring(with: m.range).filter(\.isNumber).count
                if digits >= 8 { ranges.append(m.range) }
            }
            for r in ranges {
                guard let sr = Range(r, in: s), let box = try? text.boundingBox(for: sr)?.boundingBox else { continue }
                boxes.append(box)
            }
        }
        return boxes
    }
}
