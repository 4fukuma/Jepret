import AppKit

// Jepret — pengganti Lightshot untuk Mac Apple Silicon.
// `Jepret --selftest <out.png>` merender anotasi contoh tanpa butuh izin rekam layar.
MainActor.assumeIsolated {
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--selftest" {
        exit(SelfTest.run(outputPath: CommandLine.arguments[2]) ? 0 : 1)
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
        RecordTest.run(path: CommandLine.arguments[2], quality: q, seconds: Double(CommandLine.arguments[4]) ?? 10,
                       fps: CommandLine.arguments.count >= 6 ? Int(CommandLine.arguments[5]) ?? 30 : 30)
        NSApplication.shared.run()
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
