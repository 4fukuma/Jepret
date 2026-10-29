import AppKit
import Carbon
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var recordHotKey: HotKey?
    private var menu: NSMenu!
    private var recordTimer: Timer?
    private let capture = CaptureController()
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        showIdleIcon()

        menu = NSMenu()
        menu.delegate = self
        let shot = NSMenuItem(title: "Ambil screenshot", action: #selector(takeShot), keyEquivalent: "9")
        shot.keyEquivalentModifierMask = [.command]
        shot.target = self
        menu.addItem(shot)
        let rec = NSMenuItem(title: "Rekam layar", action: #selector(startRecord), keyEquivalent: "9")
        rec.keyEquivalentModifierMask = [.command, .shift]
        rec.target = self
        menu.addItem(rec)
        let folder = NSMenuItem(title: "Buka folder rekaman", action: #selector(openRecordings), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)
        menu.addItem(.separator())
        loginItem = NSMenuItem(title: "Buka saat login", action: #selector(toggleLogin), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(loginItem)
        let perm = NSMenuItem(title: "Perbaiki izin Rekam Layar…", action: #selector(openPermission), keyEquivalent: "")
        perm.target = self
        menu.addItem(perm)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Keluar Jepret", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        // ⌘9 = shortcut Lightshot di Mac ini (dibaca dari pengaturannya), jadi kebiasaan lama tetap jalan.
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey)) { [weak self] in
            self?.capture.start()
        }
        // ⌘⇧9 = rekam layar; tekan lagi untuk berhenti.
        recordHotKey = HotKey(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey | shiftKey)) { [weak self] in
            self?.toggleRecord()
        }
        capture.onRecordingChange = { [weak self] recording in self?.recordingChanged(recording) }
        NSLog("Jepret: status item=%@ hotkey ⌘9 terdaftar=%@ izin rekam layar=%@",
              statusItem.button == nil ? "gagal" : "ok",
              hotKey?.registered == true ? "ya" : "tidak",
              CGPreflightScreenCaptureAccess() ? "ya" : "belum")
        if hotKey?.registered == false {
            let alert = NSAlert()
            alert.messageText = "Shortcut ⌘9 sedang dipakai aplikasi lain"
            alert.informativeText = "Kemungkinan Lightshot masih jalan. Tutup Lightshot, lalu buka ulang Jepret. Sementara itu, ambil screenshot dari ikon di menu bar."
            alert.runModal()
        }

        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func takeShot() {
        // Beri waktu menu menutup supaya tidak ikut terekam.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.capture.start() }
    }

    @objc private func startRecord() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.capture.start(mode: .record) }
    }

    private func toggleRecord() {
        if capture.recorder.isRecording { capture.stopRecording() } else { capture.start(mode: .record) }
    }

    @objc private func stopRecord() { capture.stopRecording() }

    @objc private func openRecordings() {
        let url = Recorder.newFileURL().deletingLastPathComponent()
        NSWorkspace.shared.open(url)
    }

    private func showIdleIcon() {
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Jepret")
        statusItem.button?.title = ""
        statusItem.button?.contentTintColor = nil
    }

    /// Saat merekam: ikon merah + timer, dan klik ikon = berhenti.
    private func recordingChanged(_ recording: Bool) {
        recordTimer?.invalidate()
        recordTimer = nil
        guard recording else {
            statusItem.menu = menu
            statusItem.button?.action = nil
            showIdleIcon()
            return
        }
        statusItem.menu = nil
        statusItem.button?.target = self
        statusItem.button?.action = #selector(stopRecord)
        statusItem.button?.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Berhenti merekam")?
            .withSymbolConfiguration(.init(paletteColors: [.systemRed]))
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.toolTip = "Klik untuk berhenti merekam (⌘⇧9)"
        updateTimer()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTimer() }
        }
    }

    private func updateTimer() {
        guard let start = capture.recorder.startedAt else { return }
        let s = Int(Date().timeIntervalSince(start))
        statusItem.button?.title = String(format: " %d:%02d", s / 60, s % 60)
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func openPermission() { Permission.resetAndRequest() }
}
