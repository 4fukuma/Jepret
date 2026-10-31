import AVFoundation
import AppKit

/// Saran jawaban saat meeting: transkrip suara terakhir di Mac, lalu Claude menulis jawaban siap ucap.
enum MeetingHelper {
    static let window = 45.0
    static let model = "claude-sonnet-5-5"

    static let system = """
    Kamu asisten pribadi di telinga "Saya" saat meeting online. Kamu menerima transkrip otomatis ±45 detik terakhir (bisa salah dengar; tafsirkan dari konteks). Suara pengguna dan peserta lain tercampur tanpa nama pembicara.
    Pengguna butuh jawaban SEKARANG dan akan membacanya sambil bicara. Format persis:

    Ditanya: <satu kalimat apa yang ditanyakan atau diminta dari Saya; kalau tidak ada, topik yang sedang dibahas>

    • <jawaban 1>
    • <jawaban 2>
    • <pertanyaan balik yang relevan>

    Aturan:
    - Tiap poin 1–2 kalimat lisan Bahasa Indonesia yang natural, langsung bisa diucapkan.
    - Hanya pakai fakta dari transkrip. Jangan mengarang angka, nama, atau janji; kalau butuh data yang tidak ada, tawarkan "saya cek dulu datanya, nanti saya kabari".
    - Tanpa pembuka, tanpa penutup, tanpa Markdown tebal.
    """

    /// Transkrip dua track lalu alirkan jawaban Claude lewat `onText` (teks utuh sejauh ini).
    static func respond(others: [Float], mine: [Float],
                        status: @escaping @Sendable (String) -> Void,
                        onText: @escaping @Sendable (String) -> Void) async throws {
        guard KeyStore.anthropicKey != nil else { throw MeetingError.noAPIKey }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("jepret-bantu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let log = tmp.appendingPathComponent("proses.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)

        status("Mendengarkan \(Int(window)) detik terakhir…")
        let began = Date()
        // Dua track dicampur jadi satu: Whisper di M1 8GB ±0,5× durasi, jadi dua kali proses terlalu lama.
        let samples = mix(others, mine)
        guard samples.contains(where: { abs($0) > 0.002 }) else { throw MeetingError.noSpeech }
        let wav = tmp.appendingPathComponent("suara.wav")
        try writeWAV(samples, to: wav)
        let lines = try await MeetingProcessor.transcribe(wav, speaker: "Suara", log: log)
        guard !lines.isEmpty else { throw MeetingError.noSpeech }
        NSLog("Jepret: bantu jawab transkrip %.1f dtk", Date().timeIntervalSince(began))

        status("Menyusun jawaban…")
        let transcript = lines.map(\.text).joined(separator: "\n")
        try await ask(transcript, onText: onText)
    }

    /// Keduanya berakhir di saat yang sama, jadi disejajarkan dari ujung.
    private static func mix(_ a: [Float], _ b: [Float]) -> [Float] {
        let (long, short) = a.count >= b.count ? (a, b) : (b, a)
        var out = long
        let shift = long.count - short.count
        for i in short.indices { out[shift + i] = max(-1, min(1, out[shift + i] + short[i])) }
        return out
    }

    private static func writeWAV(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Meeting.sampleRate, channels: 1, interleaved: false)!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Meeting.sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }

    private static func ask(_ transcript: String, onText: @escaping @Sendable (String) -> Void) async throws {
        guard let key = KeyStore.anthropicKey else { throw MeetingError.noAPIKey }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 60
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 600,
            "stream": true,
            "system": system,
            "messages": [["role": "user", "content": "<transkrip>\n\(transcript)\n</transkrip>"]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        var text = ""
        var raw = ""
        for try await line in bytes.lines {
            guard status == 200 else { raw += line; continue }
            guard line.hasPrefix("data: "), let data = line.dropFirst(6).data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let delta = event["delta"] as? [String: Any]
            if event["type"] as? String == "content_block_delta", let piece = delta?["text"] as? String {
                text += piece
                onText(text)
            } else if delta?["stop_reason"] as? String == "refusal" {
                throw MeetingError.refused("saran jawaban")
            } else if event["type"] as? String == "error" {
                throw MeetingError.api(String(data: data, encoding: .utf8) ?? "-")
            }
        }
        guard status == 200 else { throw MeetingError.api("HTTP \(status): \(raw)") }
        guard !text.isEmpty else { throw MeetingError.api("jawaban kosong") }
    }
}

/// Panel jawaban di dekat tombol melayang. Tidak merebut fokus dari Discord/Meet.
@MainActor
final class HelpPanel {
    private let panel: NSPanel
    private let title = NSTextField(labelWithString: "")
    private let text = NSTextView()
    private let scroll = NSScrollView()
    private var anchor = NSRect.zero
    private let width: CGFloat = 400

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 120),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.sharingType = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false

        let root = NSView()
        root.wantsLayer = true
        root.layer?.cornerRadius = 12
        root.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.96).cgColor
        panel.contentView = root

        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.textColor = NSColor(white: 0.7, alpha: 1)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Tutup") ?? NSImage(),
                             target: self, action: #selector(hide))
        close.isBordered = false
        close.contentTintColor = NSColor(white: 0.7, alpha: 1)

        text.isEditable = false
        text.isSelectable = false
        text.drawsBackground = false
        text.textColor = .white
        text.font = .systemFont(ofSize: 15, weight: .medium)
        text.textContainerInset = .zero
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        for v in [title, close, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 11),
            title.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -8),
            close.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            close.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
    }

    func show(near anchor: NSRect, status: String) {
        self.anchor = anchor
        text.string = ""
        title.stringValue = status
        fit()
        panel.orderFrontRegardless()
    }

    func set(status: String) { title.stringValue = status }

    func set(answer: String) {
        title.stringValue = "Saran jawaban"
        text.string = answer
        fit()
    }

    func set(error: String) {
        title.stringValue = "Belum bisa membantu"
        text.string = error
        fit()
    }

    @objc func hide() { panel.orderOut(nil) }

    private func fit() {
        text.frame.size.width = width - 28
        if let container = text.textContainer, let layout = text.layoutManager {
            layout.ensureLayout(for: container)
            let height = min(ceil(layout.usedRect(for: container).height) + 52, 440)
            let visible = NSScreen.screens.first { $0.frame.intersects(anchor) }?.visibleFrame ?? NSScreen.main?.visibleFrame ?? anchor
            var x = min(anchor.minX, visible.maxX - width - 8)
            x = max(x, visible.minX + 8)
            var y = anchor.minY - height - 44
            if y < visible.minY { y = anchor.maxY + 8 }
            panel.setFrame(NSRect(x: x, y: y, width: width, height: max(height, 64)), display: true)
        }
    }
}
