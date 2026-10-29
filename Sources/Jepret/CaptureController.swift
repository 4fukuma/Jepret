import AppKit
import UniformTypeIdentifiers

final class OverlayWindow: NSWindow {
    init(shot: Shot, controller: CaptureController) {
        super.init(contentRect: shot.screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        // Di atas menu bar & Dock, tapi di bawah popup sistem.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 2)
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let view = OverlayView(frame: NSRect(origin: .zero, size: shot.screen.frame.size),
                               image: shot.image, scale: shot.screen.backingScaleFactor)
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

    func start() {
        guard !busy, windows.isEmpty else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                show(try await Capturer.captureAll())
            } catch {
                Permission.showAlert()
            }
        }
    }

    private func show(_ shots: [Shot]) {
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        var keyWindow: OverlayWindow?
        for shot in shots {
            let w = OverlayWindow(shot: shot, controller: self)
            windows.append(w)
            w.orderFrontRegardless()
            if shot.screen.frame.contains(mouse) { keyWindow = w }
        }
        (keyWindow ?? windows.first)?.makeKeyAndOrderFront(nil)
        if let w = keyWindow ?? windows.first { w.makeFirstResponder(w.contentView) }
    }

    func cancel() { close() }

    func finish(_ image: CGImage, pointSize: NSSize, action: Action) {
        close()
        switch action {
        case .copy: Output.copy(image, pointSize: pointSize)
        case .save: Output.save(image, pointSize: pointSize)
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
    static func showAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Jepret butuh izin Rekam Layar"
        alert.informativeText = "Buka Pengaturan Sistem → Privasi & Keamanan → Rekam Layar & Audio Sistem, nyalakan Jepret, lalu buka ulang Jepret."
        alert.addButton(withTitle: "Buka Pengaturan")
        alert.addButton(withTitle: "Nanti")
        if alert.runModal() == .alertFirstButtonReturn { open() }
    }

    static func open() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
