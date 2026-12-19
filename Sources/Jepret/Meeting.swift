import AppKit
import AVFoundation
import ScreenCaptureKit
import Security

// Rekam meeting (Discord, Google Meet, dll.) → transkrip Whisper lokal → rangkuman Claude.
// Suara orang lain (keluar dari speaker Mac) dan suara kamu (mikrofon) disimpan terpisah,
// jadi transkrip bisa membedakan "Saya" dan "Peserta".

enum Meeting {
    /// Panjang pre-record, 0 = mati. 10 menit ±40 MB per track di memori.
    nonisolated(unsafe) static var prerollSeconds = UserDefaults.standard.object(forKey: "meetingPrerollSeconds") as? Double ?? 600 {
        didSet { if persistPreroll { UserDefaults.standard.set(prerollSeconds, forKey: "meetingPrerollSeconds") } }
    }
    /// Mode uji mengganti durasi pre-record tanpa menyimpan ke pengaturan pemakai.
    nonisolated(unsafe) static var persistPreroll = true
    static let sampleRate: Double = 16_000   // format yang dipakai Whisper

    static var baseFolder: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jepret Meeting")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func newFolder() -> URL {
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = "yyyy-MM-dd 'jam' HH.mm"
        var url = baseFolder.appendingPathComponent("Meeting \(f.string(from: Date()))")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = baseFolder.appendingPathComponent("Meeting \(f.string(from: Date())) (\(n))")
            n += 1
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let othersFile = "suara-peserta.m4a"
    static let mineFile = "suara-saya.m4a"
}

/// Dialog konfirmasi batal rekam: tombol bawaan (Enter) = lanjut merekam, yang merah = hapus.
enum MeetingCancel {
    @MainActor
    static func alert() -> NSAlert {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Batalkan rekaman?"
        a.informativeText = "Rekaman suara & layar meeting ini akan dihapus dan tidak dirangkum."
        a.addButton(withTitle: "Lanjut merekam").keyEquivalent = "\r"
        let delete = a.addButton(withTitle: "Hapus rekaman")
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        return a
    }
}

enum MeetingError: LocalizedError {
    case whisperMissing, modelMissing(String), noSpeech, noAPIKey, tool(String), api(String), refused(String)

    var errorDescription: String? {
        switch self {
        case .whisperMissing: return "whisper-cli belum terpasang. Jalankan: brew install whisper-cpp"
        case .modelMissing(let p): return "Model Whisper tidak ditemukan di \(p)."
        case .noSpeech: return "Tidak ada suara percakapan yang terdeteksi di rekaman."
        case .noAPIKey: return "API key Anthropic belum diatur (menu Jepret → Atur API key Anthropic…)."
        case .tool(let m): return m
        case .api(let m): return "API Anthropic: \(m)"
        case .refused(let m): return "Claude menolak merangkum (\(m))."
        }
    }
}

// MARK: - Rekam

/// Rekam suara Mac + mikrofon lewat ScreenCaptureKit, tanpa video.
@MainActor
final class MeetingRecorder {
    private var stream: SCStream?
    private var sink: MeetingSink?
    /// Rekam layar ikut meeting, satu Recorder per layar (jalur yang sama dengan ⌘⇧9).
    private struct ScreenTrack {
        let index: Int
        let label: String
        let recorder: Recorder
        let keyframes: KeyframeCollector
    }
    private var screens: [ScreenTrack] = []
    /// Layar yang gagal mulai direkam (layar lain & suara tetap jalan). Nil kalau semua berhasil.
    private(set) var screenError: Error?
    private(set) var screenErrors: [String] = []
    var screenRecording: Bool { screens.contains { $0.recorder.isRecording } }
    /// Label layar yang sedang direkam, mis. ["Layar 1 (monitor)", "Layar 2 (MacBook)"].
    var screenLabels: [String] { screens.map(\.label) }
    private(set) var startedAt: Date?
    private(set) var folder: URL?
    private(set) var micEnabled = false
    private(set) var isRecording = false
    /// Sejak kapan suara disimpan di memori (pre-record), selama belum menekan Rekam.
    private(set) var standbySince: Date?

    /// Mulai simpan suara ke memori saja. Tidak ada file sampai `start` dipanggil.
    func startStandby() async throws {
        guard stream == nil else { return }
        try await openStream(useMic: true)
        standbySince = Date()
    }

    /// Durasi diganti: yang benar-benar ada di memori tidak lebih dari batas lama.
    func prerollChanged(from old: Double) {
        guard let since = standbySince else { return }
        standbySince = Date().addingTimeInterval(-min(Date().timeIntervalSince(since), old))
    }

    /// Buang suara di memori dan lepas mic.
    func stopStandby() async {
        guard !isRecording, let stream else { return }
        try? await stream.stopCapture()
        self.stream = nil
        sink = nil
        standbySince = nil
    }

    /// Mulai merekam. Kalau sedang siaga, suara di memori jadi awal file.
    /// `recordScreen`: ikut rekam tampilan utama ke layar.mp4 + gambar kunci. Gagal rekam layar tidak
    /// menggagalkan rekaman suara (errornya di `screenError`).
    func start(folder: URL? = nil, useMic: Bool = true, recordScreen: Bool = false, screenExcludesSelf: Bool = true) async throws {
        guard !isRecording else { return }
        if stream == nil { try await openStream(useMic: useMic) }
        guard let sink else { return }
        let dir = folder ?? Meeting.newFolder()
        let buffered = try await sink.begin(folder: dir)
        self.folder = dir
        isRecording = true
        standbySince = nil
        startedAt = Date().addingTimeInterval(-buffered)
        screenError = nil
        screenErrors = []
        if recordScreen { await startScreens(folder: dir, excludeSelf: screenExcludesSelf) }
    }

    /// Semua layar yang tersambung saat mulai, masing-masing penuh, Hemat HEVC 30fps, tanpa suara
    /// (suara sudah di track meeting). Layar 1 = yang ada menu bar → layar.mp4.
    private func startScreens(folder: URL, excludeSelf: Bool) async {
        let displays = Array(NSScreen.screens.prefix(Meeting.maxScreens))
        if displays.isEmpty { screenError = CaptureError.noDisplays }
        for (i, display) in displays.enumerated() {
            let index = i + 1
            let id = (display.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            let label = ScreenInfo.label(screen: index, builtIn: CGDisplayIsBuiltin(id) != 0)
            let collector = KeyframeCollector(folder: folder, screen: index)
            let recorder = Recorder()
            do {
                try await recorder.start(screen: display, rect: NSRect(origin: .zero, size: display.frame.size),
                                         quality: .hemat, audio: .none, outputURL: folder.appendingPathComponent(Meeting.screenFile(index)),
                                         showBorder: false, excludeSelf: excludeSelf, fps: 30, frameTap: collector.tap)
            } catch {
                screenError = screenError ?? error
                screenErrors.append("\(label): \(error.localizedDescription)")
                NSLog("Jepret: rekam %@ gagal, layar lain & suara tetap jalan: %@", label, error.localizedDescription)
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(Meeting.framesDir(index)))
                continue
            }
            collector.start()
            screens.append(ScreenTrack(index: index, label: label, recorder: recorder, keyframes: collector))
        }
    }

    /// Untuk uji: tiru monitor `index` dicabut di tengah meeting.
    func simulateScreenLoss(index: Int) async {
        await screens.first { $0.index == index }?.recorder.simulateStreamLoss()
    }

    private func openStream(useMic: Bool) async throws {
        var mic = false
        if useMic, #available(macOS 15.0, *) {
            mic = await AVCaptureDevice.requestAccess(for: .audio)
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw CaptureError.noDisplays }
        let me = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])

        let config = SCStreamConfiguration()
        // Video wajib ada di SCStream; dibuat sekecil mungkin dan diabaikan.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        if #available(macOS 15.0, *), mic { config.captureMicrophone = true }

        let start = CMClockGetTime(CMClockGetHostTimeClock())
        let sink = MeetingSink(start: start, mic: mic)
        let stream = SCStream(filter: filter, configuration: config, delegate: sink)
        try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: sink.queue)
        try stream.addStreamOutput(sink, type: .audio, sampleHandlerQueue: sink.queue)
        if #available(macOS 15.0, *), mic {
            try stream.addStreamOutput(sink, type: .microphone, sampleHandlerQueue: sink.queue)
        }
        try await stream.startCapture()

        self.stream = stream
        self.sink = sink
        micEnabled = mic
    }

    /// Batalkan: hentikan rekaman tanpa diproses, lalu pindahkan folder meeting (suara, layar.mp4,
    /// gambar kunci) ke Trash supaya masih bisa diambil kalau salah klik. Mengembalikan lokasinya di Trash.
    func discard() async throws -> URL? {
        guard let folder = await stop() else { return nil }
        var trashed: NSURL?
        try FileManager.default.trashItem(at: folder, resultingItemURL: &trashed)
        return trashed as URL?
    }

    /// Suara terakhir tiap track untuk fitur Bantu jawab.
    func recentAudio() async -> (others: [Float], mine: [Float]) {
        await sink?.recentAudio() ?? ([], [])
    }

    /// Hentikan dan tutup file audio. Mengembalikan folder meeting.
    func stop() async -> URL? {
        guard isRecording, let stream, let sink else { return nil }
        try? await stream.stopCapture()
        await sink.finish()
        if let folder {
            for track in screens {
                let video = await track.recorder.stop()
                let frames = await track.keyframes.finish()
                let first = track.recorder.firstFrameTime, zero = sink.audioZero
                let lead = first.isValid && zero.isValid ? max(0, CMTimeGetSeconds(CMTimeSubtract(first, zero))) : 0
                guard video != nil else {
                    NSLog("Jepret: %@ tidak menghasilkan video", track.label)
                    continue
                }
                do {
                    try ScreenInfo(audioLead: (lead * 100).rounded() / 100, frames: frames, index: track.index, label: track.label)
                        .write(folder: folder)
                } catch {
                    NSLog("Jepret: gagal tulis %@/info.json: %@", Meeting.framesDir(track.index), error.localizedDescription)
                }
            }
        }
        screens = []
        self.stream = nil
        self.sink = nil
        startedAt = nil
        isRecording = false
        return folder
    }
}

final class MeetingSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "jepret.meeting")
    private let others: AudioTrackWriter
    private let mine: AudioTrackWriter?
    /// Waktu (jam host) yang sama dengan detik 0 di file suara.
    private(set) var audioZero = CMTime.invalid

    init(start: CMTime, mic: Bool) {
        others = AudioTrackWriter(start: start)
        mine = mic ? AudioTrackWriter(start: start) : nil
        super.init()
    }

    /// Buka file dan tulis isi memori. Mengembalikan panjang suara yang sudah masuk (detik).
    func begin(folder: URL) async throws -> Double {
        try await withCheckedThrowingContinuation { done in
            queue.async { [self] in
                do {
                    let seconds = try others.open(url: folder.appendingPathComponent(Meeting.othersFile))
                    _ = try mine?.open(url: folder.appendingPathComponent(Meeting.mineFile))
                    audioZero = others.fileZero
                    done.resume(returning: seconds)
                } catch {
                    done.resume(throwing: error)
                }
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        switch type {
        case .audio: others.append(sampleBuffer)
        case .microphone: mine?.append(sampleBuffer)
        default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        NSLog("Jepret: rekam meeting berhenti karena error: %@", error.localizedDescription)
    }

    func recentAudio() async -> (others: [Float], mine: [Float]) {
        await withCheckedContinuation { done in
            queue.async { [self] in done.resume(returning: (others.recent, mine?.recent ?? [])) }
        }
    }

    func finish() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                let end = CMClockGetTime(CMClockGetHostTimeClock())
                others.finish(at: end)
                mine?.finish(at: end)
                done.resume()
            }
        }
    }
}

/// Satu track audio → M4A 16 kHz mono. Jeda tanpa suara (mis. tidak ada yang bicara)
/// diisi hening supaya waktu di file tetap sama dengan waktu nyata; dua track jadi sejajar.
final class AudioTrackWriter {
    private var file: AVAudioFile?
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Meeting.sampleRate, channels: 1, interleaved: false)!
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let start: CMTime
    private var written: AVAudioFramePosition = 0
    private var finished = false
    /// Suara terakhir di memori, untuk pre-record dan Bantu jawab (file M4A tidak bisa dibaca selama ditulis).
    private(set) var recent: [Float] = []
    /// Waktu (jam host) untuk sampel pertama di file. Terisi saat `open`.
    private(set) var fileZero = CMTime.invalid

    init(start: CMTime) {
        self.start = start
    }

    /// Buka file, tulis isi memori sebagai awal rekaman. Mengembalikan panjangnya (detik).
    func open(url: URL) throws -> Double {
        try? FileManager.default.removeItem(at: url)
        let output = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Meeting.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let saved = Array(recent.suffix(Int(Meeting.prerollSeconds * Meeting.sampleRate)))
        let step = Int(Meeting.sampleRate)
        for from in stride(from: 0, to: saved.count, by: step) {
            let count = min(step, saved.count - from)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { continue }
            buffer.frameLength = AVAudioFrameCount(count)
            saved.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + from, count: count) }
            try output.write(from: buffer)
        }
        file = output
        let zero = Double(written - AVAudioFramePosition(saved.count)) / Meeting.sampleRate
        fileZero = CMTimeAdd(start, CMTime(seconds: zero, preferredTimescale: 48_000))
        return Double(saved.count) / Meeting.sampleRate
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard !finished, let desc = sampleBuffer.formatDescription?.audioStreamBasicDescription else { return }
        var asbd = desc
        if inputFormat == nil || inputFormat!.streamDescription.pointee.mSampleRate != asbd.mSampleRate
            || inputFormat!.channelCount != asbd.mChannelsPerFrame {
            inputFormat = AVAudioFormat(streamDescription: &asbd)
            converter = inputFormat.flatMap { AVAudioConverter(from: $0, to: format) }
        }
        guard let inputFormat, let converter else { return }

        let pts = CMTimeGetSeconds(CMTimeSubtract(sampleBuffer.presentationTimeStamp, start))
        padSilence(until: AVAudioFramePosition(max(0, pts) * Meeting.sampleRate))

        try? sampleBuffer.withAudioBufferList { list, _ in
            guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, bufferListNoCopy: list.unsafePointer) else { return }
            let capacity = AVAudioFrameCount(Double(input.frameLength) * Meeting.sampleRate / inputFormat.sampleRate) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return input
            }
            write(output)
        }
    }

    func finish(at end: CMTime) {
        padSilence(until: AVAudioFramePosition(max(0, CMTimeGetSeconds(CMTimeSubtract(end, start))) * Meeting.sampleRate))
        if #available(macOS 15.0, *) { file?.close() }
        file = nil
        finished = true
    }

    /// Isi hening kalau ada celah > 0,1 detik antara yang sudah ditulis dan posisi seharusnya.
    private func padSilence(until target: AVAudioFramePosition) {
        var gap = target - written
        guard gap > AVAudioFramePosition(Meeting.sampleRate / 10) else { return }
        while gap > 0 {
            let n = AVAudioFrameCount(min(gap, 16_000))
            guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n) else { return }
            silence.frameLength = n   // buffer baru sudah berisi nol
            write(silence)
            gap -= AVAudioFramePosition(n)
        }
    }

    private func write(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        do {
            try file?.write(from: buffer)
            written += AVAudioFramePosition(buffer.frameLength)
            recent.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            // Dipotong per menit supaya tidak menggeser array besar setiap kali suara masuk.
            let limit = Int(max(Meeting.prerollSeconds, MeetingHelper.window) * Meeting.sampleRate)
            if recent.count > limit + Int(60 * Meeting.sampleRate) { recent.removeFirst(recent.count - limit) }
        } catch {
            NSLog("Jepret: gagal tulis audio meeting: %@", error.localizedDescription)
        }
    }
}

// MARK: - Proses: transkrip + rangkuman

struct TranscriptLine {
    let start: Double
    let speaker: String
    let text: String
}

enum MeetingProcessor {
    static var modelDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Jepret/models")
    }
    static let model = "ggml-large-v3-turbo-q5_0.bin"

    static var whisperPath: String? {
        ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Transkrip semua track di folder lalu (opsional) rangkum. Mengembalikan file yang sebaiknya dibuka.
    static func process(folder: URL, summarize: Bool = true,
                        progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> URL {
        let log = folder.appendingPathComponent("proses.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)

        var lines: [TranscriptLine] = []
        let tracks = [(Meeting.othersFile, "Peserta"), (Meeting.mineFile, "Saya")]
            .filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.0).path) }
        for (i, (file, speaker)) in tracks.enumerated() {
            progress("Transkrip \(i + 1)/\(tracks.count)…")
            lines += try await transcribe(folder.appendingPathComponent(file), speaker: speaker, log: log)
        }
        lines.sort { $0.start < $1.start }
        lines = dedupeEcho(lines)
        guard !lines.isEmpty else { throw MeetingError.noSpeech }

        // Ada rekaman layar → stempel waktu = detik di layar.mp4 (suara pre-record sebelum layar jadi negatif).
        // Layar 1 gagal direkam tapi layar lain ada → acuannya layar pertama yang ada.
        let screens = ScreenInfo.loadAll(folder: folder)
        let screen = screens.first
        let lead = screen?.audioLead ?? 0
        let stamp = { (line: TranscriptLine) in signedClock(line.start - lead) }
        let transcript = lines.map { "[\(stamp($0))] \($0.speaker): \($0.text)" }.joined(separator: "\n")
        let transcriptURL = folder.appendingPathComponent("transkrip.md")
        let note = screen.map { "_Stempel waktu = detik di \($0.videoFile)\(lead > 0.5 ? "; waktu negatif = pre-record sebelum layar mulai direkam" : "")._\n\n" } ?? ""
        try ("# Transkrip — \(folder.lastPathComponent)\n\n" + note + lines.map {
            "**[\(stamp($0))] \($0.speaker):** \($0.text)  "
        }.joined(separator: "\n") + "\n").write(to: transcriptURL, atomically: true, encoding: .utf8)

        guard summarize else { return transcriptURL }
        var shots: [Summarizer.Shot] = []
        if screens.contains(where: { !$0.frames.isEmpty }) {
            progress("Memilih gambar layar…")
            shots = screenShots(folder: folder, screens: screens)
        }
        progress("Merangkum…")
        let duration = lines.last.map { clock($0.start) } ?? "-"
        let summary = try await Summarizer.summarize(transcript: transcript, title: folder.lastPathComponent, duration: duration, shots: shots)
        let summaryURL = folder.appendingPathComponent("rangkuman.md")
        let screenMeta = screens.isEmpty ? "" : " · layar: " + screens.map { "\($0.videoFile) (\($0.title), \($0.frames.count) gambar kunci)" }.joined(separator: ", ")
            + ", \(shots.count) gambar dikirim ke Claude"
        try ("# Rangkuman — \(folder.lastPathComponent)\n\n_Durasi ±\(duration) · transkrip lengkap: transkrip.md · audio: \(tracks.map(\.0).joined(separator: ", "))\(screenMeta)_\n\n"
             + summary + "\n").write(to: summaryURL, atomically: true, encoding: .utf8)
        return (try? MeetingPage.write(folder: folder)) ?? summaryURL
    }

    /// Gambar kunci untuk Claude dari semua layar (total ≤ Summarizer.maxShots), stempel = detik di layar.mp4.
    /// Label layar hanya dipasang kalau ada lebih dari satu layar.
    static func screenShots(folder: URL, screens: [ScreenInfo]) -> [Summarizer.Shot] {
        let many = screens.count > 1
        return ScreenInfo.pick(screens, folder: folder, limit: Summarizer.maxShots).compactMap { s in
            (try? Data(contentsOf: folder.appendingPathComponent(s.screen.framesDir).appendingPathComponent(s.frame.file)))
                .map { Summarizer.Shot(time: signedClock(s.time), screen: many ? s.screen.title : nil, jpeg: $0) }
        }
    }

    static func transcribe(_ audio: URL, speaker: String, log: URL) async throws -> [TranscriptLine] {
        guard let whisper = whisperPath else { throw MeetingError.whisperMissing }
        let model = modelDir.appendingPathComponent(model)
        guard FileManager.default.fileExists(atPath: model.path) else { throw MeetingError.modelMissing(model.path) }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jepret-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let wav = tmp.appendingPathComponent("audio.wav")
        try await run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", audio.path, wav.path], log: log)

        // Hanya potongan yang berisi suara yang dikirim ke Whisper. Bagian hening panjang membuat Whisper
        // mengarang ("Terima kasih.") dan menggeser cap waktu; --vad bawaan whisper.cpp 1.9.5 juga menggeser
        // cap waktu. Dengan potongan sendiri, waktu = awal potongan + waktu di dalam potongan (akurat).
        let chunks = try SpeechChunker.split(wav: wav, into: tmp)
        guard !chunks.isEmpty else { return [] }
        // Satu kali muat model untuk semua potongan. -mc 0: tanpa konteks antar-potongan (cegah kalimat berulang).
        var args = ["-m", model.path, "-l", "id", "-t", "4", "-np", "-mc", "0", "-sns", "-oj"]
        for c in chunks { args += ["-f", c.url.path] }
        try await run(whisper, args, log: log)

        var lines: [TranscriptLine] = []
        for c in chunks {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: c.url.path + ".json")),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            for seg in json["transcription"] as? [[String: Any]] ?? [] {
                let text = (seg["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let from = (seg["offsets"] as? [String: Any])?["from"] as? Double ?? 0
                guard !text.isEmpty, !isNoise(text) else { continue }
                lines.append(TranscriptLine(start: c.start + from / 1000, speaker: speaker, text: text))
            }
        }
        return lines
    }

    /// Whisper kadang "mendengar" kalimat palsu di bagian hening/musik.
    static func isNoise(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.hasPrefix("[") || t.hasPrefix("(") || t.hasPrefix("♪") { return true }
        let junk = ["terima kasih telah menonton", "terima kasih sudah menonton", "subtitle by", "sub indo by", "thank you for watching"]
        return junk.contains { t.contains($0) }
    }

    /// Kalau pakai speaker (bukan headset), mic ikut menangkap suara peserta → kalimat dobel. Buang yang dobel.
    static func dedupeEcho(_ lines: [TranscriptLine]) -> [TranscriptLine] {
        let others = lines.filter { $0.speaker == "Peserta" }
        return lines.filter { line in
            guard line.speaker == "Saya" else { return true }
            let words = Set(line.text.lowercased().split(separator: " "))
            guard words.count >= 4 else { return true }
            return !others.contains { o in
                abs(o.start - line.start) < 4 && {
                    let ow = Set(o.text.lowercased().split(separator: " "))
                    return Double(words.intersection(ow).count) / Double(words.count) > 0.6
                }()
            }
        }
    }

    /// Seperti `clock`, tapi waktu negatif ditulis "-01:23".
    static func signedClock(_ s: Double) -> String {
        s < 0 ? "-" + clock(-s) : clock(s)
    }

    static func clock(_ s: Double) -> String {
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
    }

    /// Jalankan program; keluaran masuk ke proses.log di folder meeting.
    static func run(_ exe: String, _ args: [String], log: URL) async throws {
        let handle = try FileHandle(forWritingTo: log)
        handle.seekToEndOfFile()
        handle.write("$ \(exe) \(args.joined(separator: " "))\n".data(using: .utf8)!)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.standardOutput = handle
        p.standardError = handle
        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            p.terminationHandler = { cont.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
        try? handle.close()
        if status != 0 {
            throw MeetingError.tool("\((exe as NSString).lastPathComponent) gagal (kode \(status)). Lihat proses.log di folder meeting.")
        }
    }
}

// MARK: - Claude

enum Summarizer {
    static let model = "claude-opus-5-5"

    static let system = """
    Kamu notulis rapat. Kamu menerima transkrip otomatis (Whisper) dari meeting online (Discord / Google Meet).
    "Saya" = pemilik rekaman (dari mikrofonnya). "Peserta" = semua suara lain dari aplikasi meeting; bisa lebih dari satu orang — kalau nama orang terdengar disebut, pakai namanya.
    Transkrip otomatis bisa salah dengar atau salah eja istilah: tafsirkan dari konteks, tapi jangan mengarang hal yang tidak dibicarakan.

    Tulis dalam Bahasa Indonesia santai-profesional, Markdown, dengan bagian persis ini:
    ## Ringkasan
    3–6 kalimat: tujuan meeting, apa yang dibahas, hasil akhirnya.
    ## Angka Kunci
    2–4 bullet `label: nilai` untuk angka terpenting yang benar-benar disebut (nilai sependek mungkin, mis. `Profit bersih: −Rp92 jt`). Hilangkan bagian ini kalau tidak ada angka penting.
    ## Poin Penting
    Bullet, paling penting di atas. Awali tiap bullet dengan judul tebal `**Topik:**`. Sertakan angka, nama, tanggal, harga kalau disebut.
    ## Keputusan
    Bullet keputusan yang disepakati. Tulis "Belum ada keputusan yang jelas." kalau tidak ada.
    ## Yang Harus Dikerjakan
    Checklist `- [ ] tugas — PIC: siapa — tenggat: kapan`. Pakai "belum disebut" kalau PIC/tenggat tidak jelas. Tugas untuk "Saya" taruh paling atas.
    ## Pertanyaan Terbuka
    Hal yang belum terjawab atau perlu dicek ulang. Hilangkan bagian ini kalau tidak ada.

    Langsung mulai dari "## Ringkasan", tanpa kalimat pembuka.
    """

    /// Tambahan prompt kalau ada gambar kunci dari rekaman layar.
    static let screenSystem = """

    Kamu juga menerima gambar kunci dari rekaman layar meeting (tampilan layar "Saya": slide, dokumen, dashboard, layar yang dibagikan peserta).
    Tiap gambar diberi stempel [menit:detik] yang sama dengan stempel di transkrip, jadi kamu bisa mencocokkan apa yang terlihat dengan apa yang sedang dibicarakan.
    Pakai isi layar untuk melengkapi bagian lain (angka, nama, tabel yang terlihat tapi tidak diucapkan). Jangan mengarang isi yang tidak terbaca.
    Tambahkan bagian ini tepat setelah "## Poin Penting":
    ## Yang Terlihat di Layar
    3–8 bullet momen penting di layar, urut waktu, format persis: `- [mm:ss] **Judul singkat:** apa yang terlihat dan kenapa penting.` Pakai stempel dari gambar yang relevan. Lewati layar yang tidak berhubungan dengan meeting (desktop kosong, aplikasi lain).
    """

    struct Shot {
        let time: String
        /// "Layar 2 (MacBook)" kalau meeting direkam di lebih dari satu layar.
        var screen: String? = nil
        let jpeg: Data
    }

    /// Tambahan prompt kalau gambar berasal dari beberapa layar.
    static let multiScreenSystem = """

    Meeting ini direkam di beberapa layar sekaligus (mis. MacBook + monitor). Tiap gambar diberi label layarnya, mis. [12:34 · Layar 2 (MacBook)]; stempel waktunya sudah diselaraskan, jadi gambar dari layar berbeda dengan stempel sama terlihat bersamaan.
    Karena itu format bullet di bagian "## Yang Terlihat di Layar" menjadi `- [mm:ss · Layar N] **Judul singkat:** apa yang terlihat dan kenapa penting.` (N = nomor layar gambar yang relevan).
    """

    /// Batas gambar per meeting (±1.400 token per gambar 1280px).
    static let maxShots = 40

    static func summarize(transcript: String, title: String, duration: String, shots: [Shot] = []) async throws -> String {
        guard let key = KeyStore.anthropicKey else { throw MeetingError.noAPIKey }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        // Kalau filter keamanan salah tangkap, API otomatis mencoba model cadangan.
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16_000,
            "output_config": ["effort": "medium"],
            "fallbacks": "default",
            "system": shots.isEmpty ? system : system + screenSystem + (shots.contains { $0.screen != nil } ? multiScreenSystem : ""),
            "messages": [[
                "role": "user",
                "content": userContent(transcript: transcript, title: title, duration: duration, shots: shots),
            ]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let msg = (json["error"] as? [String: Any])?["message"] as? String ?? String(data: data, encoding: .utf8) ?? "-"
            throw MeetingError.api("HTTP \(status): \(msg)")
        }
        if let usage = json["usage"] as? [String: Any] {
            NSLog("Jepret: rangkuman %d gambar, token masuk=%@ keluar=%@", shots.count,
                  "\(usage["input_tokens"] ?? "-")", "\(usage["output_tokens"] ?? "-")")
        }
        if json["stop_reason"] as? String == "refusal" {
            let category = (json["stop_details"] as? [String: Any])?["category"] as? String ?? "tanpa kategori"
            throw MeetingError.refused(category)
        }
        let text = (json["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw MeetingError.api("jawaban kosong (stop_reason=\(json["stop_reason"] ?? "-"))") }
        return text
    }

    /// Tanpa gambar: satu teks seperti sebelumnya. Dengan gambar: tiap gambar didahului stempelnya, lalu transkrip.
    static func userContent(transcript: String, title: String, duration: String, shots: [Shot]) -> Any {
        let text = "Meeting: \(title) (durasi ±\(duration))\n\n<transkrip>\n\(transcript)\n</transkrip>"
        guard !shots.isEmpty else { return text }
        let screens = Set(shots.compactMap(\.screen)).count
        var blocks: [[String: Any]] = [["type": "text", "text": "Gambar kunci rekaman layar (\(shots.count) gambar\(screens > 1 ? " dari \(screens) layar" : ""), urut waktu):"]]
        for shot in shots {
            blocks.append(["type": "text", "text": "[\(shot.time)\(shot.screen.map { " · " + $0 } ?? "")]"])
            blocks.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": shot.jpeg.base64EncodedString()]])
        }
        blocks.append(["type": "text", "text": text])
        return blocks
    }
}

// MARK: - API key di Keychain

enum KeyStore {
    private static let service = "local.calvinananda.jepret.anthropic"

    static var anthropicKey: String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecAttrAccount as String] = "api-key"
        add[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Dialog isi API key. Mengembalikan true kalau tersimpan.
    @MainActor
    static func askAndSave() -> Bool {
        let alert = NSAlert()
        alert.messageText = "API key Anthropic"
        alert.informativeText = "Dipakai untuk merangkum meeting dengan Claude. Disimpan di Keychain Mac, tidak ditulis ke file.\nBuat di console.anthropic.com → API Keys."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = KeyStore.anthropicKey == nil ? "sk-ant-…" : "•••••• (sudah ada — isi untuk mengganti)"
        alert.accessoryView = field
        alert.addButton(withTitle: "Simpan")
        alert.addButton(withTitle: "Batal")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        return save(key)
    }
}

// MARK: - Potong bagian bersuara

/// Deteksi bagian yang ada suaranya dari energi per 30 ms (ambang menyesuaikan derau ruangan),
/// lalu gabungkan jadi potongan ≤ 25 detik. Jeda > 2 detik memulai potongan baru dan heningnya dibuang.
enum SpeechChunker {
    struct Chunk { let start: Double; let url: URL }

    static let frame = 480                 // 30 ms @ 16 kHz
    static let maxChunk = 25.0             // Whisper bekerja per jendela 30 detik
    static let splitGap = 2.0
    static let pad = 0.3

    static func split(wav: URL, into dir: URL) throws -> [Chunk] {
        let file = try AVAudioFile(forReading: wav, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = file.processingFormat.sampleRate
        let frameDur = Double(frame) / rate

        // 1. Energi (dB) per frame, dibaca bertahap supaya meeting panjang tidak memakan RAM.
        var db: [Float] = []
        guard let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frame * 1000)) else { return [] }
        while file.framePosition < file.length {
            try file.read(into: buf)
            guard buf.frameLength > 0, let ch = buf.floatChannelData?[0] else { break }
            var i = 0
            while i < Int(buf.frameLength) {
                let n = min(frame, Int(buf.frameLength) - i)
                var sum: Float = 0
                for j in 0..<n { sum += ch[i + j] * ch[i + j] }
                db.append(10 * log10(max(sum / Float(n), 1e-10)))
                i += frame
            }
        }
        guard !db.isEmpty else { return [] }

        // 2. Ambang: 12 dB di atas derau (persentil 20), minimal -50 dBFS.
        let floor = db.sorted()[db.count / 5]
        let threshold = max(floor + 12, -50)
        var regions: [(Double, Double)] = []
        var runStart: Int?
        for (i, v) in db.enumerated() {
            if v > threshold { if runStart == nil { runStart = i } }
            else if let s = runStart { regions.append((Double(s) * frameDur, Double(i) * frameDur)); runStart = nil }
        }
        if let s = runStart { regions.append((Double(s) * frameDur, Double(db.count) * frameDur)) }
        // Buang letupan pendek (klik, ketukan) < 0,25 detik.
        regions = regions.filter { $0.1 - $0.0 >= 0.25 }

        // 3. Gabung jadi potongan.
        var spans: [(Double, Double)] = []
        for r in regions {
            if var last = spans.last, r.0 - last.1 <= splitGap, r.1 - last.0 <= maxChunk {
                last.1 = r.1
                spans[spans.count - 1] = last
            } else if r.1 - r.0 > maxChunk {
                // Bicara nonstop > 25 detik: belah rata.
                var s = r.0
                while s < r.1 { spans.append((s, min(s + maxChunk, r.1))); s += maxChunk }
            } else {
                spans.append(r)
            }
        }

        // 4. Tulis tiap potongan sebagai WAV 16 kHz.
        let total = Double(file.length) / rate
        var chunks: [Chunk] = []
        for (i, span) in spans.enumerated() {
            let start = max(0, span.0 - pad), end = min(total, span.1 + pad)
            let count = AVAudioFrameCount((end - start) * rate)
            guard count > 0, let piece = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { continue }
            file.framePosition = AVAudioFramePosition(start * rate)
            try file.read(into: piece, frameCount: count)
            let url = dir.appendingPathComponent(String(format: "c%05d.wav", i))
            let out = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            try out.write(from: piece)
            chunks.append(Chunk(start: start, url: url))
        }
        return chunks
    }
}
