import Accelerate
import AppKit
import AVFoundation
import CoreImage
import ImageIO

// Rekam layar saat meeting: tiap layar yang tersambung direkam sendiri (Hemat HEVC 30fps) + gambar kunci JPG.
// Layar 1 (yang ada menu bar) = layar.mp4 + layar/ seperti dulu; layar lain = layar-2.mp4 + layar-2/, dst.
// Detik di layar.mp4 = stempel waktu di transkrip.md. Layar lain diselaraskan lewat audioLead masing-masing.

extension Meeting {
    static let screenFile = "layar.mp4"
    static let framesDir = "layar"
    static let maxScreens = 6

    /// Layar 1 → "layar.mp4", layar 2 → "layar-2.mp4".
    static func screenFile(_ screen: Int) -> String { screen <= 1 ? screenFile : "layar-\(screen).mp4" }
    static func framesDir(_ screen: Int) -> String { screen <= 1 ? framesDir : "layar-\(screen)" }

    /// "Rekam layar juga" saat rekam meeting. Bawaan nyala.
    static var recordScreen: Bool {
        get { UserDefaults.standard.object(forKey: "meetingScreen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "meetingScreen") }
    }
}

/// Satu gambar kunci: file di layar/ dan detiknya di layar.mp4.
struct ScreenFrame: Codable, Equatable {
    let file: String
    let seconds: Double
    let reason: String
}

/// Isi layar/info.json (atau layar-2/info.json, dst).
struct ScreenInfo: Codable {
    /// Detik suara yang sudah terekam sebelum frame pertama layar ini (pre-record).
    /// Detik di video layar = detik di file suara − audioLead.
    var audioLead: Double
    var frames: [ScreenFrame]
    /// Nomor layar (1 = layar.mp4). Tidak ada di info.json meeting lama.
    var index: Int?
    /// Mis. "Layar 2 (MacBook)".
    var label: String?

    var screen: Int { index ?? 1 }
    var videoFile: String { Meeting.screenFile(screen) }
    var framesDir: String { Meeting.framesDir(screen) }
    var title: String { label ?? "Layar \(screen)" }

    /// "Layar 1 (MacBook)" / "Layar 2 (monitor)".
    static func label(screen: Int, builtIn: Bool) -> String {
        "Layar \(screen) (\(builtIn ? "MacBook" : "monitor"))"
    }

    /// Layar 1 saja (meeting lama hanya punya ini).
    static func load(folder: URL) -> ScreenInfo? { load(folder: folder, screen: 1) }

    /// Semua layar yang videonya ada, urut nomor.
    static func loadAll(folder: URL) -> [ScreenInfo] {
        (1...Meeting.maxScreens).compactMap { load(folder: folder, screen: $0) }
    }

    static func load(folder: URL, screen: Int) -> ScreenInfo? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.appendingPathComponent(Meeting.screenFile(screen)).path) else { return nil }
        let dir = folder.appendingPathComponent(Meeting.framesDir(screen))
        if let data = try? Data(contentsOf: dir.appendingPathComponent("info.json")),
           let info = try? JSONDecoder().decode(ScreenInfo.self, from: data) {
            return ScreenInfo(audioLead: info.audioLead,
                              frames: info.frames.filter { fm.fileExists(atPath: dir.appendingPathComponent($0.file).path) },
                              index: screen, label: info.label)
        }
        // info.json hilang (mis. Jepret tertutup paksa): baca waktu dari nama file.
        let names = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let frames = names.compactMap { name -> ScreenFrame? in
            guard let m = name.wholeMatch(of: #/(\d{2})-(\d{2})-(\d{2})\.jpg/#),
                  let h = Double(m.1), let mi = Double(m.2), let s = Double(m.3) else { return nil }
            return ScreenFrame(file: name, seconds: h * 3600 + mi * 60 + s, reason: "")
        }.sorted { $0.seconds < $1.seconds }
        return ScreenInfo(audioLead: 0, frames: frames, index: screen, label: nil)
    }

    func write(folder: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: folder.appendingPathComponent(framesDir).appendingPathComponent("info.json"))
    }

    /// Geser dari detik di video layar ini ke detik di layar.mp4 (= stempel transkrip).
    /// `base` = audioLead layar acuan (layar 1, atau layar pertama yang ada).
    func offset(base: Double) -> Double { audioLead - base }

    /// Maksimal `limit` gambar yang paling berbeda satu sama lain, urut waktu.
    func pick(folder: URL, limit: Int = 40) -> [ScreenFrame] {
        guard frames.count > limit else { return frames }
        guard limit > 0 else { return [] }
        let dir = folder.appendingPathComponent(framesDir)
        let sigs = frames.map { ScreenSignature.from(jpeg: dir.appendingPathComponent($0.file)) }
        let span = max(1, (frames.last?.seconds ?? 1) - (frames.first?.seconds ?? 0))
        func distance(_ a: Int, _ b: Int) -> Double {
            let visual = (sigs[a].isEmpty || sigs[b].isEmpty) ? 0.5 : ScreenSignature.change(sigs[a], sigs[b])
            // Sedikit bobot jarak waktu supaya gambar yang mirip tetap tersebar sepanjang meeting.
            return visual + 0.05 * abs(frames[a].seconds - frames[b].seconds) / span
        }
        // Farthest-point: mulai dari gambar pertama, lalu terus ambil yang paling jauh dari semua yang terpilih.
        var chosen = [0]
        var nearest = frames.indices.map { distance($0, 0) }
        while chosen.count < limit {
            guard let next = nearest.indices.filter({ !chosen.contains($0) }).max(by: { nearest[$0] < nearest[$1] }) else { break }
            chosen.append(next)
            for i in frames.indices { nearest[i] = min(nearest[i], distance(i, next)) }
        }
        return chosen.sorted().map { frames[$0] }
    }

    /// Jatah gambar per layar dari total `limit`: separuh dibagi rata, separuh sebanding jumlah gambar kunci
    /// (layar yang sering berubah punya lebih banyak gambar kunci). Sisa jatah layar yang gambarnya sedikit
    /// dioper ke layar lain. Jumlah ≤ limit dan tiap layar ≤ gambarnya sendiri.
    static func share(counts: [Int], limit: Int) -> [Int] {
        guard !counts.isEmpty, limit > 0 else { return counts.map { _ in 0 } }
        let total = counts.reduce(0, +)
        guard total > limit else { return counts }
        let even = limit / 2 / counts.count
        var out = counts.map { min($0, even) }
        var left = limit - out.reduce(0, +)
        while left > 0 {
            let room = counts.indices.map { counts[$0] - out[$0] }
            let open = room.reduce(0, +)
            guard open > 0 else { break }
            var given = 0
            for i in counts.indices where room[i] > 0 {
                let add = min(room[i], Int((Double(left) * Double(room[i]) / Double(open)).rounded(.down)))
                out[i] += add
                given += add
            }
            if given == 0 {
                // Pembulatan ke bawah habis: sisa 1-1 ke layar yang ruangnya paling besar.
                guard let i = counts.indices.filter({ room[$0] > 0 }).max(by: { room[$0] < room[$1] }) else { break }
                out[i] += 1
                given = 1
            }
            left -= given
        }
        return out
    }

    /// Gambar untuk Claude dari semua layar, total ≤ `limit`, urut waktu di layar.mp4.
    static func pick(_ screens: [ScreenInfo], folder: URL, limit: Int) -> [(screen: ScreenInfo, frame: ScreenFrame, time: Double)] {
        let base = screens.first?.audioLead ?? 0
        let quota = share(counts: screens.map(\.frames.count), limit: limit)
        return zip(screens, quota).flatMap { screen, n in
            screen.pick(folder: folder, limit: n).map { (screen, $0, $0.seconds + screen.offset(base: base)) }
        }.sorted { ($0.time, $0.screen.screen) < ($1.time, $1.screen.screen) }
    }
}

/// Sidik layar 96×54 berwarna (RGB) untuk mengukur seberapa besar layar berubah.
/// Berwarna supaya ganti slide dengan kecerahan mirip (mis. hijau → merah) tetap terdeteksi.
enum ScreenSignature {
    static let width = 96, height = 54
    /// Piksel dianggap berubah kalau salah satu kanal warnanya bergeser > 20 dari 255.
    static let pixelDelta = 20

    /// Bagian piksel (0…1) yang berubah.
    static func change(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var n = 0
        var i = 0
        while i < a.count {
            if abs(Int(a[i]) - Int(b[i])) > pixelDelta || abs(Int(a[i + 1]) - Int(b[i + 1])) > pixelDelta
                || abs(Int(a[i + 2]) - Int(b[i + 2])) > pixelDelta { n += 1 }
            i += 3
        }
        return Double(n) / Double(a.count / 3)
    }

    /// 4 byte per piksel → 3 byte (urutan kanal tidak penting, asal sama dalam satu sumber).
    private static func dropAlpha(_ rgba: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 3)
        for p in 0..<(width * height) {
            out[p * 3] = rgba[p * 4]
            out[p * 3 + 1] = rgba[p * 4 + 1]
            out[p * 3 + 2] = rgba[p * 4 + 2]
        }
        return out
    }

    static func from(pixels: CVPixelBuffer) -> [UInt8] {
        guard CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA else { return [] }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return [] }
        var src = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(pixels)),
                                width: vImagePixelCount(CVPixelBufferGetWidth(pixels)), rowBytes: CVPixelBufferGetBytesPerRow(pixels))
        var small = [UInt8](repeating: 0, count: width * height * 4)
        let ok = small.withUnsafeMutableBytes { raw -> Bool in
            var dst = vImage_Buffer(data: raw.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
            return vImageScale_ARGB8888(&src, &dst, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
        return ok ? dropAlpha(small) : []
    }

    static func from(image: CGImage) -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let ok = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? dropAlpha(rgba) : []
    }

    static func from(jpeg url: URL) -> [UInt8] {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 240] as CFDictionary)
        else { return [] }
        return from(image: thumb)
    }
}

/// Mengambil gambar kunci dari frame rekaman layar: tiap 30 detik, atau saat layar berubah besar
/// (>6% piksel) lalu diam lagi (supaya tidak menangkap gambar setengah bergulir/transisi).
final class KeyframeCollector: @unchecked Sendable {
    static let period = 30.0
    static let bigChange = 0.06
    static let settled = 0.02
    static let minGap = 2.0
    static let maxWidth: CGFloat = 1280

    let dir: URL
    private let queue = DispatchQueue(label: "jepret.keyframes", qos: .utility)
    private let lock = NSLock()
    private var latest: (pixels: CVPixelBuffer, seconds: Double, id: Int)?
    private var nextID = 0
    private var timer: DispatchSourceTimer?
    // Hanya dipakai di `queue`.
    private var checkedID = -1
    private var checkedSig: [UInt8] = []
    private var savedSig: [UInt8] = []
    private var savedAt = -Double.infinity
    private var frames: [ScreenFrame] = []
    private let context = CIContext(options: [.cacheIntermediates: false])

    init(folder: URL, screen: Int = 1) {
        dir = folder.appendingPathComponent(Meeting.framesDir(screen))
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Dipasang sebagai `frameTap` Recorder: hanya menyimpan frame terbaru (murah, di antrean rekam).
    var tap: RecordingSink.FrameTap {
        { [weak self] pixels, seconds in
            guard let self else { return }
            self.lock.lock()
            self.latest = (pixels, seconds, self.nextID)
            self.nextID += 1
            self.lock.unlock()
        }
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.check() }
        t.resume()
        timer = t
    }

    /// Hentikan, periksa frame terakhir sekali lagi, kembalikan daftar gambar kunci.
    func finish() async -> [ScreenFrame] {
        timer?.cancel()
        timer = nil
        return await withCheckedContinuation { done in
            queue.async { [self] in
                check()
                check()   // frame terakhir yang sama dua kali = layar sudah diam
                lock.lock(); latest = nil; lock.unlock()
                done.resume(returning: frames)
            }
        }
    }

    private func check() {
        lock.lock()
        let frame = latest
        lock.unlock()
        guard let frame else { return }

        let sig: [UInt8]
        let sinceLastCheck: Double
        if frame.id == checkedID {
            sig = checkedSig
            sinceLastCheck = 0
        } else {
            sig = ScreenSignature.from(pixels: frame.pixels)
            guard !sig.isEmpty else { return }
            sinceLastCheck = checkedSig.isEmpty ? 1 : ScreenSignature.change(sig, checkedSig)
            checkedID = frame.id
            checkedSig = sig
        }

        let reason: String
        if savedSig.isEmpty {
            reason = "awal"
        } else if frame.seconds - savedAt >= Self.period, frame.id != checkedIDAtSave {
            reason = "30 detik"
        } else if frame.seconds - savedAt >= Self.minGap - 0.05, sinceLastCheck <= Self.settled,
                  ScreenSignature.change(sig, savedSig) >= Self.bigChange {
            reason = "layar berubah"
        } else {
            return
        }
        save(frame.pixels, seconds: frame.seconds, reason: reason)
        savedSig = sig
        savedAt = frame.seconds
        checkedIDAtSave = frame.id
    }
    private var checkedIDAtSave = -1

    private func save(_ pixels: CVPixelBuffer, seconds: Double, reason: String) {
        var image = CIImage(cvPixelBuffer: pixels)
        let w = image.extent.width
        if w > Self.maxWidth {
            let f = CIFilter(name: "CILanczosScaleTransform")!
            f.setValue(image, forKey: kCIInputImageKey)
            f.setValue(Self.maxWidth / w, forKey: kCIInputScaleKey)
            f.setValue(1.0, forKey: kCIInputAspectRatioKey)
            image = f.outputImage ?? image
        }
        let name = Self.fileName(seconds)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = context.jpegRepresentation(of: image, colorSpace: space,
                                                    options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.6])
        else { return }
        do {
            try data.write(to: dir.appendingPathComponent(name))
            frames.append(ScreenFrame(file: name, seconds: (seconds * 10).rounded() / 10, reason: reason))
        } catch {
            NSLog("Jepret: gagal simpan gambar kunci: %@", error.localizedDescription)
        }
    }

    /// 754 detik → "00-12-34.jpg" (urut sesuai waktu di Finder).
    static func fileName(_ seconds: Double) -> String {
        let t = max(0, Int(seconds))
        return String(format: "%02d-%02d-%02d.jpg", t / 3600, t / 60 % 60, t % 60)
    }
}
