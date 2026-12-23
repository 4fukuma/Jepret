import AppKit

/// Panel utama saat ikon Jepret di menu bar diklik: 4 kartu besar (Screenshot, Rekam layar,
/// Layar + muka, Rekam meeting), status Penjaga Mic + meeting, dan pintasan folder.
/// Pengaturan lama tetap ada di menu ⚙ (juga lewat klik kanan ikon).
@MainActor
final class ControlPanel {
    enum Action { case shot, record, recordFace, meeting, openRecordings, openMeetings, quit }
    enum Tone { case ok, warn, live, off }

    struct State {
        var screenSince: Date?
        var meetingSince: Date?
        var meetingBusy: String?
        var meetingDetected = false
        var micLine = "Aman, mic tidak dibuka aplikasi lain"
        var micTone = Tone.ok
    }

    var onAction: (Action) -> Void = { _ in }
    var state: () -> State = { State() }
    /// Menu pengaturan (dibuka dari tombol "Pengaturan").
    var settingsMenu: NSMenu?

    private var window: PanelWindow?
    private var view: PanelView?
    private var timer: Timer?
    private var monitors: [Any] = []

    var isShown: Bool { window?.isVisible == true }

    func toggle(below button: NSStatusBarButton?) {
        isShown ? close() : show(below: button)
    }

    func show(below button: NSStatusBarButton?) {
        close()
        let view = PanelView(state: state())
        view.onAction = { [weak self] action in
            self?.close()
            self?.onAction(action)
        }
        view.onSettings = { [weak self] anchor in
            guard let self, let menu = self.settingsMenu else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
            self.close()
        }
        view.onClose = { [weak self] in self?.close() }

        let window = PanelWindow(contentRect: NSRect(origin: .zero, size: PanelView.size))
        window.contentView = view
        // Ikon bisa tersembunyi (menu bar penuh / di balik notch) → posisinya di luar layar.
        // Kalau begitu, panel muncul di kanan atas layar tempat kursor berada.
        let iconFrame = button?.window?.frame
        let iconScreen = iconFrame.flatMap { f in
            // Ikon tersembunyi diparkir macOS di luar pita menu bar → anggap tidak ada.
            NSScreen.screens.first { $0.frame.contains(NSPoint(x: f.midX, y: f.midY)) && f.midY > $0.frame.maxY - 40 }
        }
        let screen = iconScreen
            ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let anchor = iconScreen != nil ? iconFrame! : NSRect(x: visible.maxX - 40, y: visible.maxY, width: 1, height: 1)
        var x = anchor.midX - PanelView.size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - PanelView.size.width - 8)
        let y = min(anchor.minY, visible.maxY) - PanelView.size.height - 6
        window.setFrameOrigin(NSPoint(x: x, y: max(y, visible.minY + 8)))
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            window.animator().alphaValue = 1
        }
        self.window = window
        self.view = view

        // Klik di aplikasi lain → tutup. Esc → tutup.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard event.keyCode == 53 else { return event }
            MainActor.assumeIsolated { self?.close() }
            return nil
        }) { monitors.append(m) }
        // Timer & status berjalan selama panel terbuka.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let view = self.view else { return }
                view.state = self.state()
            }
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        window?.orderOut(nil)
        window = nil
        view = nil
    }

    /// Untuk `--panel-snapshot <out.png>`: render panel (diam) + `<out>-rekam.png` (merekam, mic dibuka)
    /// tanpa butuh menu bar. Diberi latar seperti desktop supaya mudah dilihat.
    static func snapshot(to url: URL) -> Bool {
        var busy = State()
        busy.meetingSince = Date().addingTimeInterval(-754)
        busy.micLine = "Mic dibuka: Discord, cahaya menyala"
        busy.micTone = .warn
        var detected = State()
        detected.meetingDetected = true
        let base = url.deletingPathExtension().path
        let cases: [(String, State)] = [(url.path, State()), (base + "-rekam.png", busy), (base + "-terdeteksi.png", detected)]
        for (path, st) in cases {
            let pad: CGFloat = 28
            let size = NSSize(width: PanelView.size.width + pad * 2, height: PanelView.size.height + pad * 2)
            let stage = SnapshotStage(frame: NSRect(origin: .zero, size: size))
            let panel = PanelView(state: st)
            panel.setFrameOrigin(NSPoint(x: pad, y: pad))
            stage.addSubview(panel)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return false }
            rep.size = size
            stage.cacheDisplay(in: stage.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]),
                  (try? png.write(to: URL(fileURLWithPath: path))) != nil else { return false }
        }
        return true
    }
}

/// Latar mirip desktop untuk snapshot.
private final class SnapshotStage: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSGradient(starting: NSColor(srgbRed: 0.20, green: 0.24, blue: 0.32, alpha: 1),
                   ending: NSColor(srgbRed: 0.36, green: 0.30, blue: 0.40, alpha: 1))?.draw(in: bounds, angle: -60)
    }
}

final class PanelWindow: NSPanel {
    init(contentRect: NSRect) {
        super.init(contentRect: contentRect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
    }
    override var canBecomeKey: Bool { true }
}

/// Warna mode gelap macOS, ditulis tetap supaya hasil snapshot = tampilan asli.
enum PanelColor {
    static let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1)
    static let red = NSColor(srgbRed: 1.00, green: 0.27, blue: 0.23, alpha: 1)
    static let purple = NSColor(srgbRed: 0.75, green: 0.35, blue: 0.95, alpha: 1)
    static let orange = NSColor(srgbRed: 1.00, green: 0.62, blue: 0.04, alpha: 1)
    static let green = NSColor(srgbRed: 0.19, green: 0.82, blue: 0.35, alpha: 1)
    static let text = NSColor(white: 0.95, alpha: 1)
    static let secondary = NSColor(white: 0.68, alpha: 1)

    static func tone(_ t: ControlPanel.Tone) -> NSColor {
        switch t {
        case .ok: return green
        case .warn: return orange
        case .live: return red
        case .off: return secondary
        }
    }
}

enum PanelSymbol {
    /// SF Symbol berwarna (digambar manual supaya ikut terbawa di snapshot).
    static func image(_ name: String, size: CGFloat, weight: NSFont.Weight = .semibold, color: NSColor) -> NSImage? {
        guard let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight)) else { return nil }
        return NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    static func draw(_ name: String, size: CGFloat, color: NSColor, centeredIn rect: NSRect, weight: NSFont.Weight = .semibold) {
        guard let img = image(name, size: size, weight: weight, color: color) else { return }
        let r = NSRect(x: rect.midX - img.size.width / 2, y: rect.midY - img.size.height / 2,
                       width: img.size.width, height: img.size.height)
        img.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

private func attrs(_ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, mono: Bool = false) -> [NSAttributedString.Key: Any] {
    let p = NSMutableParagraphStyle()
    p.lineBreakMode = .byTruncatingTail
    return [.font: mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color, .paragraphStyle: p]
}

private func clock(_ since: Date) -> String {
    let s = max(0, Int(Date().timeIntervalSince(since)))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

// MARK: - Isi panel

final class PanelView: NSView {
    static let size = NSSize(width: 372, height: 400)
    private static let pad: CGFloat = 16
    private static let cardSize = NSSize(width: (size.width - pad * 2 - 10) / 2, height: 104)

    var state: ControlPanel.State { didSet { apply(); needsDisplay = true } }
    var onAction: (ControlPanel.Action) -> Void = { _ in }
    var onSettings: (NSView) -> Void = { _ in }
    var onClose: () -> Void = {}

    private var cards: [PanelCard] = []
    private let settings = PanelPill(symbol: "gearshape", title: "Pengaturan")
    private let quit = PanelPill(symbol: "power", title: "Keluar")
    private let recordings = PanelPill(symbol: "film", title: "Folder rekaman")
    private let meetings = PanelPill(symbol: "doc.text", title: "Folder meeting")

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(state: ControlPanel.State) {
        self.state = state
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        appearance = NSAppearance(named: .darkAqua)
        let actions: [ControlPanel.Action] = [.shot, .record, .recordFace, .meeting]
        for (i, action) in actions.enumerated() {
            let card = PanelCard()
            card.frame = NSRect(x: Self.pad + CGFloat(i % 2) * (Self.cardSize.width + 10),
                                y: 52 + CGFloat(i / 2) * (Self.cardSize.height + 10),
                                width: Self.cardSize.width, height: Self.cardSize.height)
            card.onClick = { [weak self] in self?.onAction(action) }
            cards.append(card)
            addSubview(card)
        }
        let right = Self.size.width - Self.pad
        quit.frame = NSRect(x: right - quit.fittingWidth, y: 13, width: quit.fittingWidth, height: 26)
        settings.frame = NSRect(x: quit.frame.minX - 6 - settings.fittingWidth, y: 13, width: settings.fittingWidth, height: 26)
        recordings.frame = NSRect(x: Self.pad, y: 360, width: recordings.fittingWidth, height: 26)
        meetings.frame = NSRect(x: recordings.frame.maxX + 6, y: 360, width: meetings.fittingWidth, height: 26)
        settings.onClick = { [weak self] v in self?.onSettings(v) }
        quit.onClick = { [weak self] _ in self?.onAction(.quit) }
        recordings.onClick = { [weak self] _ in self?.onAction(.openRecordings) }
        meetings.onClick = { [weak self] _ in self?.onAction(.openMeetings) }
        quit.toolTip = "Keluar Jepret (⌘Q)"
        settings.toolTip = "Penjaga Mic, rekam layar saat meeting, API key, buka saat login (juga lewat klik kanan ikon)"
        [settings, quit, recordings, meetings].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func cancelOperation(_ sender: Any?) { onClose() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose() } else { super.keyDown(with: event) }
    }

    private func apply() {
        let st = state
        cards[0].model = .init(symbol: "camera.viewfinder", color: PanelColor.blue, title: "Screenshot",
                               detail: "Pilih area, coret, lalu salin", shortcut: "⌘9")
        if let since = st.screenSince {
            cards[1].model = .init(symbol: "stop.circle.fill", color: PanelColor.red, title: "Berhenti rekam",
                                   detail: "Merekam \(clock(since))", shortcut: "⇧⌘9", live: true)
            cards[2].model = .init(symbol: "person.crop.circle", color: PanelColor.purple, title: "Layar + muka",
                                   detail: "Sedang merekam layar", shortcut: nil, enabled: false)
        } else {
            cards[1].model = .init(symbol: "record.circle", color: PanelColor.red, title: "Rekam layar",
                                   detail: "MP4 ringan, tetap HD", shortcut: "⇧⌘9")
            cards[2].model = .init(symbol: "person.crop.circle", color: PanelColor.purple, title: "Layar + muka",
                                   detail: "Kamera bulat ikut terekam", shortcut: "Baru")
        }
        if let since = st.meetingSince {
            cards[3].model = .init(symbol: "stop.circle.fill", color: PanelColor.orange, title: "Berhenti & rangkum",
                                   detail: "Meeting \(clock(since))", shortcut: "⇧⌘0", live: true)
        } else if let busy = st.meetingBusy {
            cards[3].model = .init(symbol: "waveform", color: PanelColor.orange, title: "Rekam meeting",
                                   detail: busy, shortcut: "⇧⌘0", enabled: false)
        } else {
            cards[3].model = .init(symbol: "waveform.and.mic", color: PanelColor.orange, title: "Rekam meeting",
                                   detail: "Transkrip + rangkuman AI", shortcut: "⇧⌘0")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Latar panel.
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 14, yRadius: 14)
        NSColor(srgbRed: 0.105, green: 0.108, blue: 0.118, alpha: 0.98).setFill()
        bg.fill()
        NSColor(white: 1, alpha: 0.12).setStroke()
        bg.lineWidth = 1
        bg.stroke()

        // Judul.
        PanelSymbol.draw("camera.viewfinder", size: 15, color: PanelColor.text, centeredIn: NSRect(x: Self.pad, y: 16, width: 20, height: 20))
        ("Jepret" as NSString).draw(at: NSPoint(x: Self.pad + 26, y: 16), withAttributes: attrs(15, .semibold, PanelColor.text))

        // Status.
        let box = NSRect(x: Self.pad, y: 282, width: bounds.width - Self.pad * 2, height: 64)
        NSColor(white: 1, alpha: 0.045).setFill()
        NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
        let meeting: (String, ControlPanel.Tone)
        if let since = state.meetingSince {
            meeting = ("Merekam \(clock(since))", .live)
        } else if let busy = state.meetingBusy {
            meeting = (busy, .warn)
        } else if state.meetingDetected {
            meeting = ("Terdeteksi, belum direkam", .warn)
        } else {
            meeting = ("Tidak ada meeting terdeteksi", .off)
        }
        let rows: [(String, String, String, ControlPanel.Tone)] = [
            ("shield.lefthalf.filled", "Penjaga Mic", state.micLine, state.micTone),
            ("person.2.fill", "Meeting", meeting.0, meeting.1),
        ]
        for (i, row) in rows.enumerated() {
            let y = box.minY + 8 + CGFloat(i) * 24
            let tone = PanelColor.tone(row.3)
            PanelSymbol.draw(row.0, size: 11, color: tone, centeredIn: NSRect(x: box.minX + 10, y: y, width: 18, height: 24))
            (row.1 as NSString).draw(in: NSRect(x: box.minX + 34, y: y + 4, width: 84, height: 17),
                                     withAttributes: attrs(12, .regular, PanelColor.secondary))
            (row.2 as NSString).draw(in: NSRect(x: box.minX + 118, y: y + 4, width: box.width - 128, height: 17),
                                     withAttributes: attrs(12, .regular, row.3 == .off ? PanelColor.secondary : PanelColor.text))
        }
    }
}

// MARK: - Kartu

final class PanelCard: NSView {
    struct Model {
        var symbol: String
        var color: NSColor
        var title: String
        var detail: String
        var shortcut: String?
        var enabled = true
        var live = false
    }

    var model = Model(symbol: "circle", color: .white, title: "", detail: "") {
        didSet {
            needsDisplay = true
            setAccessibilityLabel("\(model.title). \(model.detail)")
            setAccessibilityEnabled(model.enabled)
        }
    }
    var onClick: () -> Void = {}
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { if model.enabled { pressed = true } }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let fire = pressed && inside
        pressed = false
        if fire { onClick() }
    }
    override func accessibilityPerformPress() -> Bool {
        guard model.enabled else { return false }
        onClick()
        return true
    }
    override func resetCursorRects() {
        if model.enabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func draw(_ dirtyRect: NSRect) {
        let m = model
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        let fill: CGFloat = !m.enabled ? 0.04 : pressed ? 0.05 : hovered ? 0.115 : 0.07
        (m.live ? m.color.withAlphaComponent(0.14) : NSColor(white: 1, alpha: fill)).setFill()
        path.fill()
        (m.live ? m.color.withAlphaComponent(0.6) : NSColor(white: 1, alpha: hovered && m.enabled ? 0.2 : 0.09)).setStroke()
        path.lineWidth = 1
        path.stroke()

        let fade: CGFloat = m.enabled ? 1 : 0.5
        let circle = NSRect(x: 12, y: 12, width: 34, height: 34)
        m.color.withAlphaComponent(0.2 * fade).setFill()
        NSBezierPath(ovalIn: circle).fill()
        PanelSymbol.draw(m.symbol, size: 15, color: m.color.withAlphaComponent(fade), centeredIn: circle)

        if let s = m.shortcut {
            let a = attrs(11, .medium, NSColor(white: 0.78, alpha: fade), mono: true)
            let w = (s as NSString).size(withAttributes: a).width
            let chip = NSRect(x: bounds.width - 12 - w - 12, y: 19, width: w + 12, height: 20)
            NSColor(white: 1, alpha: 0.08 * fade).setFill()
            NSBezierPath(roundedRect: chip, xRadius: 6, yRadius: 6).fill()
            (s as NSString).draw(at: NSPoint(x: chip.minX + 6, y: chip.minY + 3), withAttributes: a)
        }

        (m.title as NSString).draw(in: NSRect(x: 12, y: 56, width: bounds.width - 24, height: 18),
                                   withAttributes: attrs(13, .semibold, PanelColor.text.withAlphaComponent(fade)))
        let detailColor = m.live ? m.color : PanelColor.secondary.withAlphaComponent(fade)
        (m.detail as NSString).draw(in: NSRect(x: 12, y: 76, width: bounds.width - 24, height: 16),
                                    withAttributes: attrs(11.5, .regular, detailColor, mono: m.live))
    }
}

// MARK: - Tombol kecil (ikon + label)

final class PanelPill: NSView {
    let symbol: String
    let title: String
    var onClick: (NSView) -> Void = { _ in }
    private var hovered = false { didSet { needsDisplay = true } }
    private var pressed = false { didSet { needsDisplay = true } }
    private static let font = attrs(12, .regular, PanelColor.text)

    var fittingWidth: CGFloat { ceil(10 + 14 + 6 + (title as NSString).size(withAttributes: Self.font).width + 11) }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    init(symbol: String, title: String) {
        self.symbol = symbol
        self.title = title
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        let fire = pressed && bounds.contains(convert(event.locationInWindow, from: nil))
        pressed = false
        if fire { onClick(self) }
    }
    override func accessibilityPerformPress() -> Bool { onClick(self); return true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        NSColor(white: 1, alpha: pressed ? 0.05 : hovered ? 0.13 : 0.07).setFill()
        path.fill()
        PanelSymbol.draw(symbol, size: 11.5, color: NSColor(white: 0.85, alpha: 1),
                         centeredIn: NSRect(x: 10, y: 0, width: 14, height: bounds.height), weight: .medium)
        (title as NSString).draw(at: NSPoint(x: 30, y: (bounds.height - 15) / 2), withAttributes: Self.font)
    }
}
