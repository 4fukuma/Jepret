import AppKit
import UniformTypeIdentifiers

final class OverlayWindow: NSWindow {
    let shot: Shot

    init(shot: Shot, mode: CaptureMode, controller: CaptureController) {
        self.shot = shot
        super.init(contentRect: shot.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        // Di atas menu bar & Dock, tapi di bawah popup sistem.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = OverlayView(frame: NSRect(origin: .zero, size: shot.screen.frame.size),
                               image: shot.image, scale: shot.screen.backingScaleFactor, mode: mode)
        view.controller = controller
        contentView = view
        setFrame(shot.screen.frame, display: false)
        initialFirstResponder = view
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class CaptureController {
    enum Action { case copy, save }

    private var windows: [OverlayWindow] = []
    private var busy = false
    let recorder = Recorder()
    /// Dipanggil saat rekaman mulai (true) / selesai (false), untuk indikator menu bar.
    var onRecordingChange: ((Bool) -> Void)?

    func start(mode: CaptureMode = .shot) {
        guard !busy, windows.isEmpty else { return }
        if mode == .record, recorder.isRecording { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                show(try await Capturer.captureAll(), mode: mode)
            } catch {
                Permission.handle(error)
            }
        }
    }

    private func show(_ shots: [Shot], mode: CaptureMode) {
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        var keyWindow: OverlayWindow?
        for shot in shots {
            let w = OverlayWindow(shot: shot, mode: mode, controller: self)
            windows.append(w)
            w.orderFrontRegardless()
            if shot.screen.frame.contains(mouse) { keyWindow = w }
        }
        (keyWindow ?? windows.first)?.makeKeyAndOrderFront(nil)
        if let w = keyWindow ?? windows.first { w.makeFirstResponder(w.contentView) }
    }

    func cancel() {
        close()
        if !recorder.isRecording { FaceCam.shared.hide() }
    }

    /// Area rekam berubah (koordinat layar global). Gelembung kamera muncul/mengikuti bila kamera nyala.
    func recordAreaChanged(_ area: NSRect) {
        guard !recorder.isRecording else { return }
        guard RecordSettings.camera else { FaceCam.shared.hide(); return }
        if FaceCam.shared.isVisible { FaceCam.shared.follow(area) } else { FaceCam.shared.show(in: area) }
    }

    func finish(_ image: CGImage, pointSize: NSSize, action: Action) {
        close()
        switch action {
        case .copy: Output.copy(image, pointSize: pointSize)
        case .save: Output.save(image, pointSize: pointSize)
        }
    }

    /// Area dari overlay → tutup overlay → mulai rekam.
    func beginRecording(from view: OverlayView, rect: NSRect) {
        guard let screen = windows.first(where: { $0.contentView === view })?.shot.screen else { return }
        close()
        Task { @MainActor in
            do {
                let face = RecordSettings.camera ? FaceCam.shared.windowID.map { [$0] } ?? [] : []
                try await recorder.start(screen: screen, rect: rect,
                                         quality: RecordSettings.quality, audio: RecordSettings.audio,
                                         fps: RecordSettings.fps, includeWindows: face)
                onRecordingChange?(true)
            } catch {
                FaceCam.shared.hide()
                NSApp.activate(ignoringOtherApps: true)
                NSAlert(error: error).runModal()
            }
        }
    }

    func stopRecording() {
        guard recorder.isRecording else { return }
        Task { @MainActor in
            let url = await recorder.stop()
            FaceCam.shared.hide()
            onRecordingChange?(false)
            guard let url else {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Rekaman gagal disimpan"
                alert.informativeText = "Coba rekam ulang. Kalau terulang, buka Console dan cari \"Jepret:\"."
                alert.runModal()
                return
            }
            // Siap tempel ke WhatsApp/Finder, dan tunjukkan filenya.
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func close() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
    }
}

enum Output {
    static func png(_ image: CGImage, pointSize: NSSize) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = pointSize // simpan DPI Retina (144) supaya ukuran tampil benar
        return rep.representation(using: .png, properties: [:])
    }

    static func copy(_ image: CGImage, pointSize: NSSize) {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = pointSize
        let item = NSPasteboardItem()
        if let data = rep.representation(using: .png, properties: [:]) { item.setData(data, forType: .png) }
        if let tiff = rep.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }

    static func save(_ image: CGImage, pointSize: NSSize) {
        guard let data = png(image, pointSize: pointSize) else { return }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = defaultName()
        panel.directoryURL = lastDirectory
        panel.level = .modalPanel
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url)
            lastDirectory = url.deletingLastPathComponent()
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    private static func defaultName() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "id_ID")
        f.dateFormat = "yyyy-MM-dd 'jam' HH.mm.ss"
        return "Jepret \(f.string(from: Date())).png"
    }

    private static var lastDirectory: URL {
        get {
            if let path = UserDefaults.standard.string(forKey: "lastSaveDir") {
                return URL(fileURLWithPath: path)
            }
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        }
        set { UserDefaults.standard.set(newValue.path, forKey: "lastSaveDir") }
    }
}

enum Permission {
    /// Izin Rekam Layar macOS terikat ke tanda tangan build. Toggle di Pengaturan bisa
    /// tampak "nyala" padahal milik build lama, jadi tawarkan reset + minta ulang.
    static func handle(_ error: Error) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if CGPreflightScreenCaptureAccess() {
            let ns = error as NSError
            alert.messageText = "Gagal mengambil screenshot"
            alert.informativeText = "\(ns.localizedDescription) (\(ns.domain) \(ns.code))\n\nKalau izin baru saja dinyalakan, buka ulang Jepret."
            alert.addButton(withTitle: "Buka Ulang Jepret")
            alert.addButton(withTitle: "Tutup")
            if alert.runModal() == .alertFirstButtonReturn { relaunch() }
            return
        }
        alert.messageText = "Izin Rekam Layar untuk Jepret belum aktif"
        alert.informativeText = """
        Kalau di Pengaturan Jepret sudah tampak nyala, itu izin untuk versi Jepret sebelumnya.

        Klik "Reset Izin": Jepret menghapus izin lamanya lalu meminta ulang. Nyalakan Jepret di \
        Pengaturan, lalu pilih "Keluar & Buka Ulang" kalau macOS menawarkannya.
        """
        alert.addButton(withTitle: "Reset Izin")
        alert.addButton(withTitle: "Buka Pengaturan")
        alert.addButton(withTitle: "Nanti")
        switch alert.runModal() {
        case .alertFirstButtonReturn: resetAndRequest()
        case .alertSecondButtonReturn: open()
        default: break
        }
    }

    static func resetAndRequest() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", "ScreenCapture", Bundle.main.bundleIdentifier ?? "local.calvinananda.jepret"]
        try? p.run()
        p.waitUntilExit()
        CGRequestScreenCaptureAccess()
        open()
    }

    static func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; /usr/bin/open \"\(Bundle.main.bundlePath)\""]
        try? p.run()
        NSApp.terminate(nil)
    }
}
