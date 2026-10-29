import AppKit

// Jepret — pengganti Lightshot untuk Mac Apple Silicon.
// `Jepret --selftest <out.png>` merender anotasi contoh tanpa butuh izin rekam layar.
MainActor.assumeIsolated {
    if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--selftest" {
        exit(SelfTest.run(outputPath: CommandLine.arguments[2]) ? 0 : 1)
    }

    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
