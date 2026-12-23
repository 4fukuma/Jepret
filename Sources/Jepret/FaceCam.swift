import AppKit
import AVFoundation

/// Gelembung kamera bulat (muka) seperti Loom. Jendela kecil di atas layar yang ikut terekam
/// karena memang tampil di layar. Seret = pindah, klik = ganti ukuran (kecil/sedang/besar).
@MainActor
final class FaceCam {
    static let shared = FaceCam()

    enum Size: Int, CaseIterable {
        case kecil, sedang, besar
        var points: CGFloat { [140, 200, 280][rawValue] }
        var label: String { ["Kecil", "Sedang", "Besar"][rawValue] }
    }

    static var size: Size {
        get {
            guard UserDefaults.standard.object(forKey: "recCameraSize") != nil else { return .sedang }
            return Size(rawValue: UserDefaults.standard.integer(forKey: "recCameraSize")) ?? .sedang
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "recCameraSize") }
    }

    private var panel: BubblePanel?
    private var bubble: BubbleView?
    private var session: AVCaptureSession?
    /// Setelah diseret manual, gelembung tidak lagi mengikuti area pilihan.
    private var userMoved = false

    var isVisible: Bool { panel?.isVisible == true }
    var windowID: CGWindowID? { isVisible ? panel.map { CGWindowID($0.windowNumber) } : nil }
    var frame: NSRect? { isVisible ? panel?.frame : nil }
    var cameraRunning: Bool { session?.isRunning == true }

    /// Tampilkan gelembung di pojok kiri bawah `area` (koordinat layar global).
    func show(in area: NSRect) {
        if panel == nil { build() }
        userMoved = false
        place(in: area)
        panel?.orderFrontRegardless()
        startCamera()
    }

    /// Ikuti area pilihan selama gelembung belum digeser manual.
    func follow(_ area: NSRect) {
        guard isVisible, !userMoved else { return }
        place(in: area)
    }

    func hide() {
        panel?.orderOut(nil)
        bubble?.setPreview(nil)
        if let s = session {
            DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() }
        }
        session = nil
    }

    // MARK: - Jendela

    private func build() {
        let d = Self.size.points
        let p = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: d, height: d))
        let v = BubbleView(frame: NSRect(x: 0, y: 0, width: d, height: d))
        v.onClick = { [weak self] in self?.cycleSize() }
        v.onDragEnd = { [weak self] in self?.userMoved = true }
        p.contentView = v
        panel = p
        bubble = v
    }

    private func place(in area: NSRect) {
        let d = Self.size.points
        let margin: CGFloat = 24
        let origin = NSPoint(x: area.minX + margin, y: area.minY + margin)
        setFrame(NSRect(origin: origin, size: NSSize(width: d, height: d)))
    }

    private func cycleSize() {
        guard let panel else { return }
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        Self.size = Size(rawValue: (Self.size.rawValue + 1) % Size.allCases.count) ?? .sedang
        let d = Self.size.points
        setFrame(NSRect(x: center.x - d / 2, y: center.y - d / 2, width: d, height: d))
    }

    private func setFrame(_ rect: NSRect) {
        guard let panel else { return }
        var r = rect
        // Jangan sampai keluar layar.
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }) ?? NSScreen.main {
            let f = screen.frame
            r.origin.x = min(max(r.minX, f.minX), f.maxX - r.width)
            r.origin.y = min(max(r.minY, f.minY), f.maxY - r.height)
        }
        panel.setFrame(r, display: true)
        bubble?.layoutBubble()
        panel.invalidateShadow()
    }

    // MARK: - Kamera

    private func startCamera() {
        guard session == nil else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureCamera()
        case .notDetermined:
            bubble?.showMessage("Izinkan kamera…", symbol: "video")
            AVCaptureDevice.requestAccess(for: .video) { ok in
                Task { @MainActor in
                    guard self.isVisible else { return }
                    if ok { self.configureCamera() } else { self.showDenied() }
                }
            }
        default:
            showDenied()
        }
    }

    private func showDenied() {
        bubble?.showMessage("Izin kamera ditolak\nklik kanan → Pengaturan", symbol: "video.slash")
    }

    private func configureCamera() {
        guard session == nil else { return }
        let s = AVCaptureSession()
        s.sessionPreset = .high
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), s.canAddInput(input)
        else {
            bubble?.showMessage("Kamera tidak ditemukan", symbol: "video.slash")
            return
        }
        s.addInput(input)
        let layer = AVCaptureVideoPreviewLayer(session: s)
        layer.videoGravity = .resizeAspectFill
        if let c = layer.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true      // seperti cermin / FaceTime
        }
        bubble?.setPreview(layer)
        session = s
        DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
    }

    static func openCameraSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Panel tanpa bingkai, tidak mengambil fokus (Enter/Esc tetap ke overlay), di atas overlay pilih area.
final class BubblePanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 3)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        // Harus terlihat oleh ScreenCaptureKit, karena gelembung memang ikut direkam.
        sharingType = .readOnly
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class BubbleView: NSView {
    var onClick: (() -> Void)?
    var onDragEnd: (() -> Void)?

    private let clip = CALayer()
    private let ring = CAShapeLayer()
    private var preview: CALayer?
    private let message = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var dragStart: NSPoint?
    private var originStart: NSPoint = .zero
    private var moved = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = .clear
        clip.masksToBounds = true
        clip.backgroundColor = NSColor(white: 0.16, alpha: 1).cgColor
        layer?.addSublayer(clip)
        ring.fillColor = nil
        ring.strokeColor = NSColor(white: 1, alpha: 0.92).cgColor
        ring.lineWidth = 3
        layer?.addSublayer(ring)

        icon.contentTintColor = NSColor(white: 0.85, alpha: 1)
        message.font = .systemFont(ofSize: 11, weight: .regular)
        message.textColor = NSColor(white: 0.9, alpha: 1)
        message.alignment = .center
        message.maximumNumberOfLines = 3
        addSubview(icon)
        addSubview(message)
        showMessage("", symbol: "person.fill")
        toolTip = "Seret untuk pindah · klik untuk ganti ukuran · klik kanan untuk opsi"
        layoutBubble()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func layoutBubble() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        clip.frame = b
        clip.cornerRadius = b.width / 2
        preview?.frame = clip.bounds
        let inset = ring.lineWidth / 2
        ring.path = CGPath(ellipseIn: b.insetBy(dx: inset, dy: inset), transform: nil)
        ring.frame = b
        CATransaction.commit()
        let s: CGFloat = min(40, b.width * 0.22)
        icon.frame = NSRect(x: b.midX - s / 2, y: b.midY - s / 2 + (message.stringValue.isEmpty ? 0 : 16), width: s, height: s)
        message.frame = NSRect(x: 12, y: b.midY - 40, width: b.width - 24, height: 36)
    }

    func setPreview(_ layer: CALayer?) {
        preview?.removeFromSuperlayer()
        preview = layer
        if let layer {
            clip.addSublayer(layer)
            icon.isHidden = true
            message.isHidden = true
        } else {
            icon.isHidden = false
        }
        layoutBubble()
    }

    func showMessage(_ text: String, symbol: String) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: text)?
            .withSymbolConfiguration(.init(pointSize: 28, weight: .regular))
        icon.isHidden = false
        message.stringValue = text
        message.isHidden = text.isEmpty
        layoutBubble()
    }

    // Hanya area lingkaran yang menerima klik.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        let r = bounds.width / 2
        let dx = p.x - bounds.midX, dy = p.y - bounds.midY
        return dx * dx + dy * dy <= r * r ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = NSEvent.mouseLocation
        originStart = window?.frame.origin ?? .zero
        moved = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let window else { return }
        let now = NSEvent.mouseLocation
        let dx = now.x - start.x, dy = now.y - start.y
        if !moved, dx * dx + dy * dy < 9 { return }
        moved = true
        window.setFrameOrigin(NSPoint(x: originStart.x + dx, y: originStart.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        if moved { onDragEnd?() } else { onClick?() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        for size in FaceCam.Size.allCases {
            let item = NSMenuItem(title: "Ukuran \(size.label)", action: #selector(pickSize(_:)), keyEquivalent: "")
            item.tag = size.rawValue
            item.target = self
            item.state = size == FaceCam.size ? .on : .off
            m.addItem(item)
        }
        m.addItem(.separator())
        let settings = NSMenuItem(title: "Pengaturan izin Kamera…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        m.addItem(settings)
        return m
    }

    @objc private func pickSize(_ sender: NSMenuItem) {
        // Putar sampai ukuran yang dipilih; cycleSize menjaga titik tengah.
        var guardCount = 0
        while FaceCam.size.rawValue != sender.tag, guardCount < 3 {
            onClick?()
            guardCount += 1
        }
    }

    @objc private func openSettings() { FaceCam.openCameraSettings() }
}
