import AppKit
import AVFoundation
import ScreenCaptureKit

enum CaptureMode { case shot, record }

enum RecordQuality: Int, CaseIterable {
    case hemat, standar, tajam

    var label: String {
        switch self {
        case .hemat: return "Hemat"
        case .standar: return "Standar"
        case .tajam: return "Tajam"
        }
    }

    var hint: String {
        switch self {
        case .hemat: return "Hemat: ukuran tampilan, HEVC, file paling kecil (untuk WhatsApp)"
        case .standar: return "Standar: ukuran tampilan, H.264, paling kompatibel"
        case .tajam: return "Tajam: resolusi Retina penuh, file paling besar"
        }
    }

    /// Bitrate rata-rata. Isi layar mudah dikompres, jadi bit per piksel kecil sudah cukup tajam.
    /// Batas atas/bawah ikut naik sebanding fps supaya ketajaman per frame sama.
    func bitrate(width: Int, height: Int, fps: Int = 30) -> Int {
        let pixelsPerSecond = Double(width * height * fps)
        let k = Double(fps) / 30
        switch self {
        case .hemat: return Int(min(max(pixelsPerSecond * 0.025, 500_000 * k), 1_500_000 * k))
        case .standar: return Int(min(max(pixelsPerSecond * 0.06, 1_500_000 * k), 4_000_000 * k))
        case .tajam: return Int(min(max(pixelsPerSecond * 0.05, 4_000_000 * k), 12_000_000 * k))
        }
    }

    var codec: AVVideoCodecType { self == .hemat ? .hevc : .h264 }
}

enum RecordAudio: Int, CaseIterable {
    // rawValue disimpan di UserDefaults ("recAudio"): jangan ubah urutan, case baru di akhir.
    case none, system, mic, systemMic

    /// Urutan saat tombol suara diklik.
    static let cycle: [RecordAudio] = [.none, .system, .systemMic, .mic]

    var next: RecordAudio {
        let i = RecordAudio.cycle.firstIndex(of: self) ?? 0
        return RecordAudio.cycle[(i + 1) % RecordAudio.cycle.count]
    }

    var usesSystem: Bool { self == .system || self == .systemMic }
    var usesMic: Bool { self == .mic || self == .systemMic }

    var symbol: String {
        switch self {
        case .none: return "speaker.slash"
        case .system: return "speaker.wave.2"
        case .mic: return "mic"
        case .systemMic: return "speaker.wave.2"
        }
    }

    var hint: String {
        switch self {
        case .none: return "Tanpa suara"
        case .system: return "Suara Mac (yang keluar dari speaker)"
        case .mic: return "Mikrofon saja"
        case .systemMic: return "Suara Mac + Mikrofon (digabung jadi satu suara)"
        }
    }

    /// Ikon tombol. "Suara Mac + Mikrofon" = speaker dan mic berdampingan.
    func image(pointSize: CGFloat = 14) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard self == .systemMic else {
            return NSImage(systemSymbolName: symbol, accessibilityDescription: hint)?.withSymbolConfiguration(config)
        }
        let small = NSImage.SymbolConfiguration(pointSize: pointSize - 3, weight: .medium)
        guard let speaker = NSImage(systemSymbolName: "speaker.wave.2", accessibilityDescription: nil)?.withSymbolConfiguration(small),
              let mic = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)?.withSymbolConfiguration(small)
        else { return nil }
        let gap: CGFloat = 1
        let size = NSSize(width: speaker.size.width + gap + mic.size.width, height: max(speaker.size.height, mic.size.height))
        let image = NSImage(size: size, flipped: false) { _ in
            speaker.draw(in: NSRect(x: 0, y: (size.height - speaker.size.height) / 2, width: speaker.size.width, height: speaker.size.height))
            mic.draw(in: NSRect(x: speaker.size.width + gap, y: (size.height - mic.size.height) / 2, width: mic.size.width, height: mic.size.height))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = hint
        return image
    }
}

enum RecordSettings {
    static var quality: RecordQuality {
        get { RecordQuality(rawValue: UserDefaults.standard.integer(forKey: "recQuality")) ?? .hemat }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "recQuality") }
    }
    /// 30 atau 60. 60fps ±1,4× lebih besar (terukur: Hemat 7,3 → 10,3 MB/menit).
    static var fps: Int {
        get { UserDefaults.standard.integer(forKey: "recFPS") == 60 ? 60 : 30 }
        set { UserDefaults.standard.set(newValue == 60 ? 60 : 30, forKey: "recFPS") }
    }
    static var audio: RecordAudio {
        // Belum pernah dipilih → Suara Mac (dulu "Tanpa suara", sehingga rekaman tidak bersuara).
        get {
            guard UserDefaults.standard.object(forKey: "recAudio") != nil else { return .system }
            return RecordAudio(rawValue: UserDefaults.standard.integer(forKey: "recAudio")) ?? .system
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "recAudio") }
    }
    /// Gelembung kamera (muka) ikut tampil & terekam saat rekam layar, seperti Loom.
    static var camera: Bool {
        get { UserDefaults.standard.bool(forKey: "recCamera") }
        set { UserDefaults.standard.set(newValue, forKey: "recCamera") }
    }
}

/// Rekam satu area layar ke MP4 lewat ScreenCaptureKit + AVAssetWriter (bitrate terkendali).
@MainActor
final class Recorder {
    private var stream: SCStream?
    private var sink: RecordingSink?
    private var border: RecordingBorder?
    private(set) var startedAt: Date?
    private(set) var url: URL?
    private var audio: RecordAudio = .none
    var isRecording: Bool { stream != nil }
    /// Waktu (jam host) frame pertama = detik 0 di MP4. Terisi setelah frame pertama masuk.
    var firstFrameTime: CMTime { sink?.firstFrameTime ?? lastFirstFrameTime }
    private var lastFirstFrameTime = CMTime.invalid

    /// `rect` dalam koordinat titik layar `screen` (asal kiri-bawah, seperti NSView).
    func start(screen: NSScreen, rect: NSRect, quality: RecordQuality, audio: RecordAudio,
               outputURL: URL? = nil, showBorder: Bool = true, excludeSelf: Bool = true, fps: Int = 30,
               frameTap: RecordingSink.FrameTap? = nil, includeWindows: [CGWindowID] = []) async throws {
        guard stream == nil else { return }
        if audio.usesMic {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if !granted { throw RecorderError.micDenied }
            guard #available(macOS 15.0, *) else { throw RecorderError.micNeedsMacOS15 }
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let display = content.displays.first(where: { $0.displayID == number.uint32Value })
        else { throw CaptureError.noDisplays }
        // Bingkai merah & jendela Jepret lain tidak ikut terekam, kecuali `includeWindows` (gelembung kamera).
        let me = excludeSelf ? content.applications.filter { $0.processID == getpid() } : []
        let keep = content.windows.filter { includeWindows.contains($0.windowID) }
        if keep.count != includeWindows.count {
            NSLog("Jepret: %d dari %d jendela pengecualian tidak ditemukan", includeWindows.count - keep.count, includeWindows.count)
        }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: keep)

        let outScale: CGFloat = quality == .tajam ? screen.backingScaleFactor : 1
        let width = Int(rect.width * outScale) & ~1   // encoder butuh ukuran genap
        let height = Int(rect.height * outScale) & ~1
        guard width >= 16, height >= 16 else { throw RecorderError.areaTooSmall }

        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: rect.minX, y: screen.frame.height - rect.maxY, width: rect.width, height: rect.height)
        config.width = width
        config.height = height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        config.showsCursor = true
        config.queueDepth = 6
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.sampleRate = 48_000
        config.channelCount = audio == .mic ? 1 : 2
        config.capturesAudio = audio.usesSystem
        config.excludesCurrentProcessAudio = true
        if #available(macOS 15.0, *), audio.usesMic {
            config.captureMicrophone = true
        }

        let fileURL = outputURL ?? Recorder.newFileURL()
        try? FileManager.default.removeItem(at: fileURL)
        let sink = try RecordingSink(url: fileURL, width: width, height: height,
                                     codec: quality.codec, bitrate: quality.bitrate(width: width, height: height, fps: fps), fps: fps,
                                     audio: audio)
        sink.frameTap = frameTap
        let stream = SCStream(filter: filter, configuration: config, delegate: sink)
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
        if audio.usesSystem {
            try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
        }
        if #available(macOS 15.0, *), audio.usesMic {
            try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
        }
        try await stream.startCapture()

        self.stream = stream
        self.sink = sink
        self.url = fileURL
        self.audio = audio
        self.startedAt = Date()
        if showBorder {
            border = RecordingBorder(rect: rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
            border?.orderFrontRegardless()
        }
    }

    /// Stream putus sendiri (mis. monitor dicabut). Rekaman tetap ditutup rapi saat `stop`.
    var lost: Bool { sink?.lostAt != nil }

    /// Untuk uji: tiru monitor dicabut — stream berhenti, file belum ditutup.
    func simulateStreamLoss() async {
        guard let stream, let sink else { return }
        try? await stream.stopCapture()
        sink.streamLost()
    }

    /// Hentikan dan tutup file. Mengembalikan URL MP4 yang sudah final.
    func stop() async -> URL? {
        guard let stream, let sink else { return nil }
        border?.orderOut(nil)
        border = nil
        try? await stream.stopCapture()
        await sink.finish()
        lastFirstFrameTime = sink.firstFrameTime
        self.stream = nil
        self.sink = nil
        startedAt = nil
        guard !sink.failed, let url else { return nil }
        if audio == .systemMic {
            // Suara Mac & mic ada di 2 track → gabung jadi 1 track. Gagal = tetap pakai file 2 track.
            do {
                try await AudioMix.mixAudioTracks(at: url)
            } catch {
                NSLog("Jepret: %@", error.localizedDescription)
            }
        }
        return url
    }

    static func newFileURL() -> URL {
        let dir = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Jepret")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = "yyyy-MM-dd 'jam' HH.mm.ss"
        return dir.appendingPathComponent("Rekaman Jepret \(f.string(from: Date())).mp4")
    }
}

enum RecorderError: LocalizedError {
    case micDenied, micNeedsMacOS15, areaTooSmall, writerFailed(String)

    var errorDescription: String? {
        switch self {
        case .micDenied: return "Izin mikrofon untuk Jepret belum diberikan (Pengaturan Sistem → Privasi & Keamanan → Mikrofon)."
        case .micNeedsMacOS15: return "Rekam mikrofon butuh macOS 15 atau lebih baru."
        case .areaTooSmall: return "Area terlalu kecil untuk direkam."
        case .writerFailed(let msg): return "Gagal menulis video: \(msg)"
        }
    }
}

/// Menerima frame & audio dari SCStream di antrean sendiri, lalu menulis ke MP4.
final class RecordingSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    /// Frame utuh + detiknya di MP4. Dipanggil di antrean sink; jangan lama-lama di sini.
    typealias FrameTap = @Sendable (CVPixelBuffer, Double) -> Void
    let queue = DispatchQueue(label: "jepret.recording")
    var frameTap: FrameTap?
    private(set) var firstFrameTime = CMTime.invalid
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    /// Suara Mac (SCStream .audio) dan mikrofon (.microphone) di track terpisah.
    private let systemInput: AVAssetWriterInput?
    private let micInput: AVAssetWriterInput?
    private var sessionStarted = false
    private var lastVideoTime = CMTime.invalid
    private(set) var failed = false
    /// Stream berhenti sendiri (mis. monitor dicabut): file ditutup di waktu ini, bukan saat tombol berhenti.
    private(set) var lostAt: CMTime?

    init(url: URL, width: Int, height: Int, codec: AVVideoCodecType, bitrate: Int, fps: Int, audio: RecordAudio) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoExpectedSourceFrameRateKey: fps,
            AVVideoMaxKeyFrameIntervalKey: fps * 2,
        ]
        if codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ])
        videoInput.expectsMediaDataInRealTime = true
        writer.add(videoInput)

        func audioTrack(_ writer: AVAssetWriter, channels: Int) -> AVAssetWriterInput {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: channels == 1 ? 64_000 : 128_000,
            ])
            a.expectsMediaDataInRealTime = true
            writer.add(a)
            return a
        }
        // Urutan track: suara Mac dulu, lalu mic (AudioMix.defaultVolumes mengikuti urutan ini).
        systemInput = audio.usesSystem ? audioTrack(writer, channels: 2) : nil
        micInput = audio.usesMic ? audioTrack(writer, channels: 1) : nil

        guard writer.startWriting() else {
            throw RecorderError.writerFailed(writer.error?.localizedDescription ?? "tidak diketahui")
        }
        super.init()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, writer.status == .writing else { return }
        if type == .screen {
            // Frame "idle" (layar tidak berubah) tidak membawa gambar: lewati, file jadi kecil.
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: raw) == .complete
            else { return }
            let time = sampleBuffer.presentationTimeStamp
            if !sessionStarted {
                writer.startSession(atSourceTime: time)
                sessionStarted = true
                firstFrameTime = time
            }
            if videoInput.isReadyForMoreMediaData {
                videoInput.append(sampleBuffer)
                lastVideoTime = time
            }
            if let frameTap, let pixels = sampleBuffer.imageBuffer {
                frameTap(pixels, CMTimeGetSeconds(CMTimeSubtract(time, firstFrameTime)))
            }
        } else if sessionStarted {
            let input: AVAssetWriterInput?
            switch type {
            case .audio: input = systemInput
            case .microphone: input = micInput
            default: input = nil
            }
            if let input, input.isReadyForMoreMediaData { input.append(sampleBuffer) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("Jepret: rekaman berhenti karena error: %@", error.localizedDescription)
        streamLost()
    }

    /// Catat waktu stream putus supaya frame terakhir tidak ditahan sampai tombol berhenti ditekan.
    func streamLost() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async { [self] in if lostAt == nil { lostAt = now } }
    }

    func finish() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                guard sessionStarted else {
                    writer.cancelWriting()
                    failed = true
                    done.resume()
                    return
                }
                // Tahan frame terakhir sampai detik berhenti, walau layar diam di akhir.
                let now = lostAt ?? CMClockGetTime(CMClockGetHostTimeClock())
                writer.endSession(atSourceTime: CMTimeMaximum(now, lastVideoTime))
                videoInput.markAsFinished()
                systemInput?.markAsFinished()
                micInput?.markAsFinished()
                writer.finishWriting { [self] in
                    if writer.status != .completed {
                        NSLog("Jepret: gagal menutup file: %@", writer.error?.localizedDescription ?? "-")
                        failed = true
                    }
                    done.resume()
                }
            }
        }
    }
}

/// Bingkai merah di sekeliling area yang sedang direkam (tidak ikut terekam, tembus klik).
final class RecordingBorder: NSWindow {
    init(rect: NSRect) {
        let frame = rect.insetBy(dx: -3, dy: -3)
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = BorderView(frame: NSRect(origin: .zero, size: frame.size))
    }

    private final class BorderView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.setLineDash([6, 4], count: 2, phase: 0)
            NSColor.systemRed.setStroke()
            path.stroke()
        }
    }
}
