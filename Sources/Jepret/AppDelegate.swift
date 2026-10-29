import AppKit
import Carbon
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private let capture = CaptureController()
    private var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Jepret")

        let menu = NSMenu()
        menu.delegate = self
        let shot = NSMenuItem(title: "Ambil screenshot", action: #selector(takeShot), keyEquivalent: "9")
        shot.keyEquivalentModifierMask = [.command]
        shot.target = self
        menu.addItem(shot)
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
