import AppKit
import AVFoundation

/// Catatan hasil untuk mode uji `--meeting-help`.
final class FirstMark: @unchecked Sendable {
    var value = 0.0
    var text = ""
    func once(_ v: Double) { if value == 0 { value = v } }
}

// Jepret — pengganti Lightshot untuk Mac Apple Silicon.
// `Jepret --selftest <out.png>` merender anotasi contoh tanpa butuh izin rekam layar.
MainActor.assumeIsolated {
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--selftest" {
        exit(SelfTest.run(outputPath: CommandLine.arguments[2]) ? 0 : 1)
    }

    // `Jepret --mixtest <folder>`: uji penggabungan suara Mac + mic jadi 1 track (tanpa memutar suara).
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--mixtest" {
        let folder = CommandLine.arguments[2]
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        Task.detached { ok = await MixTest.run(folder: folder); sem.signal() }
        sem.wait()
        exit(ok ? 0 : 1)
    }

    // `open -n Jepret.app --args --capture-test <out.txt>`: tulis status izin + hasil/error capture asli.
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--capture-test" {
        let out = CommandLine.arguments[2]
        Task { @MainActor in
            var lines = ["preflight=\(CGPreflightScreenCaptureAccess())"]
            do {
                let shots = try await Capturer.captureAll()
                lines.append("OK shots=\(shots.count) " + shots.map { "\($0.image.width)x\($0.image.height)" }.joined(separator: ","))
            } catch {
                let ns = error as NSError
                lines.append("ERROR domain=\(ns.domain) code=\(ns.code) \(ns.localizedDescription)")
            }
            try? lines.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }

    if CommandLine.arguments.count >= 5, CommandLine.arguments[1] == "--record-test" {
        let q: RecordQuality = ["hemat": .hemat, "standar": .standar, "tajam": .tajam][CommandLine.arguments[3]] ?? .hemat
        NSApplication.shared.setActivationPolicy(.accessory)
        // Argumen ke-7 opsional: suara (none|system|mic|systemMic).
        let audio: RecordAudio = CommandLine.arguments.count >= 7
            ? (["none": .none, "system": .system, "mic": .mic, "systemMic": .systemMic][CommandLine.arguments[6]] ?? .none) : .none
        RecordTest.run(path: CommandLine.arguments[2], quality: q, seconds: Double(CommandLine.arguments[4]) ?? 10,
                       fps: CommandLine.arguments.count >= 6 ? Int(CommandLine.arguments[5]) ?? 30 : 30, audio: audio)
        NSApplication.shared.run()
    }

    // `--meeting-process <folder> [--no-summary]`: transkrip (+ rangkum) folder meeting, hasil ke <folder>/tes-hasil.txt.
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--meeting-process" {
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let summarize = !CommandLine.arguments.contains("--no-summary")
        Task {
            let began = Date()
            var line: String
            do {
                let url = try await MeetingProcessor.process(folder: folder, summarize: summarize)
                line = "OK \(url.lastPathComponent) waktu=\(Int(Date().timeIntervalSince(began)))s"
            } catch {
                line = "ERROR \(error.localizedDescription)"
            }
            try? line.write(to: folder.appendingPathComponent("tes-hasil.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }

    // `--meeting-record-test <folder> <detik> [mic]`: rekam suara meeting N detik, laporan ke <folder>/tes-rekam.txt.
    if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--meeting-record-test" {
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let seconds = Double(CommandLine.arguments[3]) ?? 10
        let useMic = CommandLine.arguments.contains("mic")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { @MainActor in
            let rec = MeetingRecorder()
            var lines: [String] = []
            do {
                try await rec.start(folder: folder, useMic: useMic)
                try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
                _ = await rec.stop()
                for name in [Meeting.othersFile, Meeting.mineFile] {
                    let url = folder.appendingPathComponent(name)
                    guard let f = try? AVAudioFile(forReading: url) else { lines.append("\(name): tidak ada"); continue }
                    let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                    lines.append(String(format: "%@: durasi=%.1fs ukuran=%dKB", name, Double(f.length) / f.fileFormat.sampleRate, size / 1024))
                }
                lines.insert("OK mic=\(rec.micEnabled)", at: 0)
            } catch {
                lines.append("ERROR \(error.localizedDescription)")
            }
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("tes-rekam.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.run()
    }

    // `--meeting-screen-test <folder> <detik> [slide|gerak] [detik-siaga] [cabut]`: rekam meeting + semua layar, laporan ke <folder>/tes-layar.txt.
    if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--meeting-screen-test" {
        let args = CommandLine.arguments
        NSApplication.shared.setActivationPolicy(.accessory)
        MeetingScreenTest.run(folder: URL(fileURLWithPath: args[2]), seconds: Double(args[3]) ?? 10,
                              moving: args.count >= 5 && args[4] == "gerak", standby: args.count >= 6 ? Double(args[5]) ?? 0 : 0,
                              unplug: args.count >= 7 && args[6] == "cabut")
        NSApplication.shared.run()
    }

    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--mic-hold" {
        MicGuardTest.hold(seconds: Double(CommandLine.arguments[2]) ?? 5)
    }

    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--mic-discord-test" {
        NSApplication.shared.setActivationPolicy(.accessory)
        MicDiscordTest.run(folder: URL(fileURLWithPath: CommandLine.arguments[2]))
        NSApplication.shared.run()
    }

    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--mic-guard-test" {
        NSApplication.shared.setActivationPolicy(.accessory)
        MicGuardTest.run(folder: URL(fileURLWithPath: CommandLine.arguments[2]))
        NSApplication.shared.run()
    }

    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--meeting-cancel-test" {
        NSApplication.shared.setActivationPolicy(.accessory)
        MeetingCancelTest.run(folder: URL(fileURLWithPath: CommandLine.arguments[2]))
        NSApplication.shared.run()
    }

    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--cancel-dialog-snapshot" {
        NSApplication.shared.setActivationPolicy(.accessory)
        MeetingCancelTest.dialogSnapshot(out: URL(fileURLWithPath: CommandLine.arguments[2]))
        NSApplication.shared.run()
    }

    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--float-dock-test" {
        NSApplication.shared.setActivationPolicy(.accessory)
        FloatDockTest.run(folder: URL(fileURLWithPath: CommandLine.arguments[2]))
        NSApplication.shared.run()
    }

    // `--panel-snapshot <out.png>`: render panel kartu menu bar (+ varian -rekam/-terdeteksi) tanpa menu bar.
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--panel-snapshot" {
        NSApplication.shared.setActivationPolicy(.prohibited)
        exit(ControlPanel.snapshot(to: URL(fileURLWithPath: CommandLine.arguments[2])) ? 0 : 1)
    }

    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--float-snapshot" {
        NSApplication.shared.setActivationPolicy(.prohibited)
        MeetingFloat().snapshot(to: URL(fileURLWithPath: CommandLine.arguments[2]))
        exit(0)
    }

    // `--meeting-preroll-test <folder> <detik-siaga> <detik-rekam>`: laporan ke <folder>/tes-preroll.txt.
    if CommandLine.arguments.count >= 5, CommandLine.arguments[1] == "--meeting-preroll-test" {
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let before = Double(CommandLine.arguments[3]) ?? 5, after = Double(CommandLine.arguments[4]) ?? 5
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        Task { @MainActor in
            let rec = MeetingRecorder()
            var lines: [String] = []
            do {
                try await rec.startStandby()
                try await Task.sleep(nanoseconds: UInt64(before * 1e9))
                lines.append("file saat siaga: \((try? FileManager.default.contentsOfDirectory(atPath: folder.path).count) ?? 0)")
                try await rec.start(folder: folder)
                lines.append(String(format: "timer mulai dari %.1fs", Date().timeIntervalSince(rec.startedAt ?? Date())))
                try await Task.sleep(nanoseconds: UInt64(after * 1e9))
                _ = await rec.stop()
                for name in [Meeting.othersFile, Meeting.mineFile] {
                    guard let f = try? AVAudioFile(forReading: folder.appendingPathComponent(name)) else { lines.append("\(name): tidak ada"); continue }
                    lines.append(String(format: "%@: durasi=%.1fs", name, Double(f.length) / f.fileFormat.sampleRate))
                }
            } catch {
                lines.append("ERROR \(error.localizedDescription)")
            }
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("tes-preroll.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApplication.shared.run()
    }

    // `--meeting-help <folder> <detik-mulai> <hasil.txt>`: uji Bantu jawab dari potongan rekaman.
    if CommandLine.arguments.count >= 5, CommandLine.arguments[1] == "--meeting-help" {
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let from = Double(CommandLine.arguments[3]) ?? 0
        let out = CommandLine.arguments[4]
        func slice(_ name: String) -> [Float] {
            guard let f = try? AVAudioFile(forReading: folder.appendingPathComponent(name), commonFormat: .pcmFormatFloat32, interleaved: false),
                  let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(MeetingHelper.window * f.fileFormat.sampleRate)) else { return [] }
            f.framePosition = AVAudioFramePosition(from * f.fileFormat.sampleRate)
            try? f.read(into: b)
            return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
        }
        Task {
            let others = slice(Meeting.othersFile), mine = slice(Meeting.mineFile)
            let began = Date()   // Mulai setelah baca file: di app asli suaranya sudah di memori.
            let first = FirstMark()
            let latest = FirstMark()
            var result = ""
            do {
                try await MeetingHelper.respond(others: others, mine: mine) { _ in } onText: { text in
                    first.once(Date().timeIntervalSince(began))
                    latest.text = text
                }
                result = String(format: "OK kata-pertama=%.1fs selesai=%.1fs transkrip=%.1fs\n", first.value, Date().timeIntervalSince(began), MeetingHelper.transcribeSeconds) + latest.text + "\n\n--- transkrip ---\n" + MeetingHelper.lastTranscript
            } catch {
                result = "ERROR \(error.localizedDescription)"
            }
            try? result.write(toFile: out, atomically: true, encoding: .utf8)
            exit(0)
        }
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
    }

    // `--meeting-html <folder>`: buat ulang rangkuman.html dari rangkuman.md, tanpa panggil API.
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--meeting-html" {
        exit((try? MeetingPage.write(folder: URL(fileURLWithPath: CommandLine.arguments[2]))) == nil ? 1 : 0)
    }

    // `open -n -W Jepret.app --args --facecam-test <folder>`: gelembung kamera ikut terekam? → <folder>/tes-kamera.txt
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--facecam-test" {
        NSApplication.shared.setActivationPolicy(.accessory)
        FaceCamTest.run(folder: CommandLine.arguments[2])
        NSApplication.shared.run()
    }

    if CommandLine.arguments.count >= 2, CommandLine.arguments[1] == "--meeting-detect" {
        print(MeetingDetector.report().joined(separator: "\n"))
        exit(0)
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
