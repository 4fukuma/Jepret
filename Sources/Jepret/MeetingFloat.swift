import AppKit
import CoreAudio

/// Deteksi meeting tanpa izin tambahan: tanya CoreAudio proses mana yang sedang
/// memakai mikrofon dan speaker. Meeting dianggap jalan kalau aplikasi meeting
/// (Discord, browser untuk Google Meet, Zoom, Teams, Slack) membuka mic DAN audio keluar.
enum MeetingDetector {
    private static let apps = ["com.hnc.discord", "com.google.chrome", "com.apple.safari", "com.apple.webkit",
                               "company.thebrowser", "com.microsoft.edgemac", "com.brave.browser",
                               "org.mozilla.firefox", "us.zoom.xos", "com.microsoft.teams", "com.tinyspeck.slackmacgap"]

    static func meetingActive() -> Bool {
        guard #available(macOS 14.4, *) else { return false }
        var input = false, output = false
        for process in processObjects() {
            guard let bundle = bundleID(process)?.lowercased(),
                  apps.contains(where: { bundle.hasPrefix($0) }) else { continue }
            input = input || flag(process, kAudioProcessPropertyIsRunningInput)
            output = output || flag(process, kAudioProcessPropertyIsRunningOutput)
        }
        return input && output
    }

    /// Untuk `--meeting-detect`: daftar proses yang sedang memakai audio.
    static func report() -> [String] {
        guard #available(macOS 14.4, *) else { return ["butuh macOS 14.4+"] }
        return processObjects().compactMap { p in
            let input = flag(p, kAudioProcessPropertyIsRunningInput), output = flag(p, kAudioProcessPropertyIsRunningOutput)
            guard input || output else { return nil }
            return "\(bundleID(p) ?? "?") mic=\(input) speaker=\(output)"
        } + ["meeting=\(meetingActive())"]
    }

    @available(macOS 14.4, *)
    private static func processObjects() -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    @available(macOS 14.4, *)
    private static func bundleID(_ process: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func flag(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr && value != 0
    }
}

/// Tab rekam meeting: ramping, hitam, menempel rata di tepi kanan/kiri layar MacBook, teks vertikal.
/// Seret naik-turun; dilepas jauh dari tepi → menempel lagi ke tepi terdekat. Sisi dan tinggi diingat.
/// Klik = mulai/berhenti. Klik kanan / tahan = opsi (Pre-Record, Rekam layar juga).
/// Garis tepi berkedip oranye kalau meeting terdeteksi tapi belum direkam, kuning kalau
/// meeting sepertinya sudah selesai tapi rekaman masih jalan.
@MainActor
final class MeetingFloat {
    enum State: Equatable {
        case idle, recording(Date), busy(String)
    }

    enum Side: String { case left, right }

    var onClick: () -> Void = {}
    var onHelp: () -> Void = {}
    /// "✕ Batal" (segmen di bawah tab atau menu opsi) saat merekam.
    var onCancel: () -> Void = {}
    /// Durasi pre-record diganti lewat menu opsi.
    var onPrerollChange: (Double) -> Void = { _ in }
    /// Dipanggil saat meeting mulai/berhenti terdeteksi.
    var onMeetingChange: (Bool) -> Void = { _ in }
    /// Panjang suara yang tersimpan di memori (detik); nil kalau pre-record tidak jalan.
    var prerollSeconds: () -> Int? = { nil }
    private(set) var state: State = .idle
    private(set) var meetingOn = false {
        didSet { if meetingOn != oldValue { onMeetingChange(meetingOn) } }
    }
    private var hits = 0
    private var misses = 0
    private var tick: Timer?
    private let panel: NSPanel
    private let tab = EdgeTab()
    private let helpPanel: NSPanel
    private let helpPill = HelpPill()
    private let cancelPanel: NSPanel
    private let cancelTab = EdgeTab()
    private let menuTarget = MenuTarget()
    private var dragging = false

    static let width: CGFloat = 28
    /// Pita atas yang dihindari supaya tidak menutupi tombol merah-kuning-hijau jendela yang dimaksimalkan.
    static let titleBarBand: CGFloat = 56

    var frame: NSRect { panel.frame }
    var panelFrame: NSRect { panel.frame }
    var level: NSWindow.Level { panel.level }
    var behavior: NSWindow.CollectionBehavior { panel.collectionBehavior }
    /// Untuk uji: arah teks (−90° = dibaca atas→bawah di kanan, +90° di kiri) dan sudut yang membulat.
    var textRotation: CGFloat { tab.rotation }
    var roundedCorners: CACornerMask { tab.layer?.maskedCorners ?? [] }
    var title: String { tab.text }
    var cancelFrame: NSRect? { cancelPanel.isVisible ? cancelPanel.frame : nil }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "floatMeeting") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "floatMeeting") }
    }

    /// Mode uji memakai posisi sendiri tanpa menimpa pengaturan pemakai.
    nonisolated(unsafe) static var persist = true
    nonisolated(unsafe) private static var testSide: Side?
    nonisolated(unsafe) private static var testY: Double?

    static var side: Side {
        get {
            if !persist { return testSide ?? .right }
            if let raw = UserDefaults.standard.string(forKey: "floatEdgeSide"), let s = Side(rawValue: raw) { return s }
            // Posisi bebas dari versi lama → sisi terdekat.
            if let old = UserDefaults.standard.string(forKey: "floatMeetingOrigin"), let screen = homeScreen() {
                return NSPointFromString(old).x < screen.frame.midX ? .left : .right
            }
            return .right
        }
        set { if persist { UserDefaults.standard.set(newValue.rawValue, forKey: "floatEdgeSide") } else { testSide = newValue } }
    }

    /// Titik tengah tab: 0 (bawah) … 1 (atas) di dalam area yang boleh ditempati.
    static var heightFraction: Double {
        get {
            if !persist { return testY ?? 0.7 }
            if let v = UserDefaults.standard.object(forKey: "floatEdgeY") as? Double { return min(max(v, 0), 1) }
            if let old = UserDefaults.standard.string(forKey: "floatMeetingOrigin"), let screen = homeScreen() {
                let v = screen.visibleFrame
                return min(max(Double((NSPointFromString(old).y - v.minY) / max(1, v.height)), 0), 1)
            }
            return 0.7
        }
        set { if persist { UserDefaults.standard.set(newValue, forKey: "floatEdgeY") } else { testY = newValue } }
    }

    /// Layar MacBook (bawaan). Laptop tertutup / Mac desktop → layar utama.
    static func homeScreen() -> NSScreen? {
        NSScreen.screens.first { screen in
            guard let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(n.uint32Value) != 0
        } ?? NSScreen.screens.first
    }

    /// Area vertikal yang boleh: di atas Dock, di bawah pita judul jendela.
    static func area(on screen: NSScreen) -> ClosedRange<CGFloat> {
        let v = screen.visibleFrame
        let low = v.minY + 8
        return low...max(low, v.maxY - titleBarBand)
    }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 180),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        helpPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: 30),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        cancelPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 80),
                              styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        for p in [panel, helpPanel, cancelPanel] {
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.hidesOnDeactivate = false
        }
        helpPanel.sharingType = .none
        helpPanel.contentView = helpPill
        helpPill.onClick = { [weak self] in self?.onHelp() }
        helpPanel.setContentSize(NSSize(width: helpPill.fittingWidth, height: 30))
        cancelTab.top = 9
        cancelTab.gap = 8
        cancelTab.bottom = 10
        cancelTab.clickOnly = true
        cancelTab.show(text: "BATAL", dot: false, symbol: "xmark", alert: nil, tip: "Batalkan rekaman ini (dihapus, tidak dirangkum)")
        cancelTab.setAccessibilityLabel("Batalkan rekaman")
        cancelTab.onClick = { [weak self] in self?.onCancel() }
        cancelPanel.contentView = cancelTab
        panel.contentView = tab
        tab.onClick = { [weak self] in
            guard let self else { return }
            if case .busy = self.state { return }
            self.onClick()
        }
        tab.onMenu = { [weak self] in self?.showMenu() }
        tab.onDragBegan = { [weak self] in
            self?.dragging = true
            self?.helpPanel.orderOut(nil)
            self?.cancelPanel.orderOut(nil)
        }
        tab.onDragged = { [weak self] dx, dy in self?.drag(dx: dx, dy: dy) }
        tab.onDragEnded = { [weak self] in self?.endDrag() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout(animated: false) }
        }
        render()
    }

    func setVisible(_ visible: Bool) {
        if visible {
            layout(animated: false)
            panel.orderFrontRegardless()
            tick = tick ?? Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.poll() }
            }
            poll()
        } else {
            panel.orderOut(nil)
            tick?.invalidate()
            tick = nil
        }
        updateHelp()
    }

    func set(_ state: State) {
        self.state = state
        render()
        updateHelp()
    }

    // MARK: - Tepi layar

    func targetFrame() -> NSRect {
        guard let screen = Self.homeScreen() else { return panel.frame }
        let height = tab.fittingHeight
        let area = Self.area(on: screen)
        let fraction = CGFloat(min(max(Self.heightFraction, 0), 1))
        var center = area.lowerBound + fraction * (area.upperBound - area.lowerBound)
        center = min(max(center, area.lowerBound + height / 2), area.upperBound - height / 2)
        let v = screen.visibleFrame
        let x = Self.side == .right ? v.maxX - Self.width : v.minX
        return NSRect(x: x, y: (center - height / 2).rounded(), width: Self.width, height: height)
    }

    /// Tempelkan tab ke tepi sesuai sisi dan tinggi.
    func layout(animated: Bool) {
        guard !dragging else { return }
        tab.side = Self.side
        let target = targetFrame()
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                panel.animator().setFrame(target, display: true)
            }
        } else {
            panel.setFrame(target, display: true)
        }
        updateHelp()
    }

    private func drag(dx: CGFloat, dy: CGFloat) {
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + dx, y: panel.frame.minY + dy))
    }

    /// Dilepas: tempel ke tepi terdekat (kiri/kanan) layar MacBook, tinggi dijepit ke area yang boleh.
    func endDrag() {
        dragging = false
        guard let screen = Self.homeScreen() else { return }
        let f = panel.frame
        Self.side = f.midX < screen.frame.midX ? .left : .right
        let area = Self.area(on: screen)
        let half = tab.fittingHeight / 2
        let center = min(max(f.midY, area.lowerBound + half), area.upperBound - half)
        Self.heightFraction = Double((center - area.lowerBound) / max(1, area.upperBound - area.lowerBound))
        layout(animated: true)
    }

    /// Untuk uji: seret tab ke titik tertentu lalu lepas.
    func simulateDrag(to origin: NSPoint) {
        dragging = true
        drag(dx: origin.x - panel.frame.minX, dy: origin.y - panel.frame.minY)
        endDrag()
    }

    static func isDrag(from a: NSPoint, to b: NSPoint) -> Bool { EdgeTab.isDrag(from: a, to: b) }

    /// Untuk uji: anggap aplikasi meeting sedang aktif (tanpa garis "selesai?").
    func simulateMeeting(_ on: Bool) { meetingOn = on; render() }

    /// Bantu jawab: kapsul kecil di samping dalam tab, sejajar ujung atasnya, hanya saat merekam.
    private func updateHelp() {
        guard case .recording = state, panel.isVisible, !dragging else {
            for p in [helpPanel, cancelPanel] {
                panel.removeChildWindow(p)
                p.orderOut(nil)
            }
            return
        }
        let f = targetFrame()
        // ✕ Batal: segmen kecil gaya tab, 4 pt di bawah tab (di atasnya kalau mentok Dock).
        cancelTab.side = Self.side
        let ch = cancelTab.fittingHeight
        let low = Self.homeScreen().map { Self.area(on: $0).lowerBound } ?? 0
        let cy = f.minY - 4 - ch >= low ? f.minY - 4 - ch : f.maxY + 4
        cancelPanel.setFrame(NSRect(x: f.minX, y: cy, width: Self.width, height: ch), display: true)
        if cancelPanel.parent == nil { panel.addChildWindow(cancelPanel, ordered: .above) }
        cancelPanel.orderFrontRegardless()
        let w = helpPanel.frame.width
        helpPanel.setFrameOrigin(NSPoint(x: Self.side == .right ? f.minX - w - 6 : f.maxX + 6, y: f.maxY - 30))
        if helpPanel.parent == nil { panel.addChildWindow(helpPanel, ordered: .above) }
        helpPanel.orderFrontRegardless()
    }

    /// Tiap detik: perbarui timer, dan tiap 2 detik cek apakah meeting jalan.
    /// Butuh 2 kali berturut-turut (±4 dtk) untuk "terdeteksi" dan 15 dtk sepi untuk "selesai",
    /// supaya tidak berkedip karena notifikasi suara sesaat.
    private var second = 0
    private func poll() {
        second += 1
        if second % 2 == 0 {
            if MeetingDetector.meetingActive() { hits += 1; misses = 0 } else { misses += 1; hits = 0 }
            if hits >= 2 { meetingOn = true }
            if misses >= 8 { meetingOn = false }
        }
        render()
    }

    private func render() {
        let before = tab.fittingHeight
        switch state {
        case .idle:
            let saved = meetingOn ? prerollSeconds().map { String(format: " Pre-Record menyimpan %d:%02d terakhir.", $0 / 60, $0 % 60) } ?? "" : ""
            tab.show(text: "REKAM MEETING", dot: false, symbol: "mic.fill", alert: meetingOn ? .systemOrange : nil,
                     tip: (meetingOn ? "Discord/Meet sedang memakai mic tapi belum direkam — klik untuk mulai (⌘⇧0)."
                                     : "Klik untuk mulai rekam meeting (⌘⇧0).") + saved + " Klik kanan/tahan: opsi. Seret: pindah.")
        case .recording(let start):
            let s = Int(Date().timeIntervalSince(start))
            let time = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                                 : String(format: "%02d:%02d", s / 60, s % 60)
            tab.show(text: "\(time) BERHENTI", dot: true, symbol: "mic.fill",
                     alert: meetingOn || s < 20 ? nil : .systemYellow,
                     tip: meetingOn || s < 20 ? "Merekam meeting — klik untuk berhenti & rangkum (⌘⇧0)"
                                              : "Meeting sepertinya sudah selesai — klik untuk berhenti & rangkum (⌘⇧0)")
        case .busy(let text):
            tab.show(text: text.uppercased(), dot: false, symbol: "waveform", alert: nil, tip: "Sedang memproses meeting")
        }
        if !dragging, abs(tab.fittingHeight - before) > 0.5 || abs(panel.frame.height - tab.fittingHeight) > 0.5 {
            layout(animated: false)
        }
    }

    /// Untuk `--float-snapshot <folder>`: render tiap status ke PNG (tanpa izin rekam layar).
    func snapshot(to folder: URL) {
        let cases: [(String, State, Bool)] = [("1-idle", .idle, false), ("2-terdeteksi", .idle, true),
                                              ("3-rekam", .recording(Date().addingTimeInterval(-754)), true),
                                              ("4-selesai", .recording(Date().addingTimeInterval(-3725)), false),
                                              ("5-proses", .busy("Merangkum…"), false)]
        for (name, state, on) in cases {
            meetingOn = on
            prerollSeconds = { on ? 200 : nil }
            set(state)
            tab.layer?.removeAnimation(forKey: "pulse")
            tab.frame = NSRect(x: 0, y: 0, width: Self.width, height: tab.fittingHeight)
            guard let rep = tab.bitmapImageRepForCachingDisplay(in: tab.bounds) else { continue }
            tab.cacheDisplay(in: tab.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = NSMenuItem(title: "Pre-Record", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        for (label, seconds) in [("1 menit", 60.0), ("5 menit", 300.0), ("10 menit", 600.0), ("Mati", 0.0)] {
            let item = NSMenuItem(title: label, action: #selector(MenuTarget.pick(_:)), keyEquivalent: "")
            item.target = menuTarget
            item.tag = Int(seconds)
            item.state = Meeting.prerollSeconds == seconds ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let screen = NSMenuItem(title: "Rekam layar juga", action: #selector(MenuTarget.toggleScreen(_:)), keyEquivalent: "")
        screen.target = menuTarget
        screen.state = Meeting.recordScreen ? .on : .off
        screen.toolTip = "Tampilan utama ikut direkam ke layar.mp4 + gambar kunci untuk rangkuman"
        menu.addItem(screen)
        if case .recording = state {
            menu.addItem(.separator())
            let cancel = NSMenuItem(title: "Batalkan rekaman…", action: #selector(MenuTarget.cancel(_:)), keyEquivalent: "")
            cancel.target = menuTarget
            menu.addItem(cancel)
        }
        menuTarget.onPick = { [weak self] seconds in self?.onPrerollChange(seconds) }
        menuTarget.onCancel = { [weak self] in self?.onCancel() }
        // Menu muncul di sisi dalam tab (tidak keluar layar).
        let x = Self.side == .right ? -(menu.size.width + 4) : tab.bounds.maxX + 4
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: tab.bounds.maxY), in: tab)
    }
}

private final class MenuTarget: NSObject {
    var onPick: (Double) -> Void = { _ in }
    @objc func pick(_ sender: NSMenuItem) { onPick(Double(sender.tag)) }
    @objc func toggleScreen(_ sender: NSMenuItem) { Meeting.recordScreen.toggle() }
    var onCancel: () -> Void = {}
    @objc func cancel(_ sender: NSMenuItem) { onCancel() }
}

/// Tab vertikal: hitam pekat, sudut membulat hanya di sisi dalam, ikon kecil di ujung atas,
/// teks kapital kecil berjarak lebar diputar 90° (kanan: dibaca atas→bawah, kiri: bawah→atas).
/// Klik = aksi, seret (> ambang) = pindah, klik kanan / Ctrl-klik / tahan 0,5 dtk = opsi.
private final class EdgeTab: NSView {
    static let dragThreshold: CGFloat = 5
    static func isDrag(from a: NSPoint, to b: NSPoint) -> Bool { hypot(b.x - a.x, b.y - a.y) >= dragThreshold }

    var onClick: () -> Void = {}
    var onMenu: () -> Void = {}
    var onDragBegan: () -> Void = {}
    var onDragged: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onDragEnded: () -> Void = {}
    var side: MeetingFloat.Side = .right { didSet { updateCorners(); needsDisplay = true } }
    var rotation: CGFloat { side == .right ? -90 : 90 }
    private(set) var text = ""
    private var dot = false
    private var symbol = "mic.fill"
    private var mouseStart: NSPoint?
    private var last: NSPoint?
    private var dragged = false
    private var menuShown = false
    private var hold: DispatchWorkItem?

    static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let kern: CGFloat = 3.2
    static let iconSize: CGFloat = 11
    var top: CGFloat = 14
    var gap: CGFloat = 12
    var bottom: CGFloat = 18
    /// Segmen kecil (mis. Batal): hanya klik, tanpa seret & menu.
    var clickOnly = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 6
        layer?.borderWidth = 0
        updateCorners()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateCorners() {
        // Sisi yang menempel tepi layar lurus; sisi dalam membulat.
        layer?.maskedCorners = side == .right ? [.layerMinXMinYCorner, .layerMinXMaxYCorner]
                                              : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
    }

    private var attributed: NSAttributedString {
        let s = NSMutableAttributedString()
        if dot {
            s.append(NSAttributedString(string: "●  ", attributes: [.font: NSFont.systemFont(ofSize: 8.5), .foregroundColor: NSColor.systemRed]))
        }
        s.append(NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: NSColor.white, .kern: Self.kern]))
        return s
    }

    /// Tinggi tab = ikon + jarak + panjang teks + bantalan.
    var fittingHeight: CGFloat { ceil(top + Self.iconSize + gap + attributed.size().width + bottom) }

    func show(text: String, dot: Bool, symbol: String, alert: NSColor?, tip: String) {
        self.text = text
        self.dot = dot
        self.symbol = symbol
        toolTip = tip
        setAccessibilityLabel((dot ? "Sedang merekam, " : "") + text.lowercased())
        if let alert {
            layer?.borderWidth = 1.5
            layer?.borderColor = alert.cgColor
            if layer?.animation(forKey: "pulse") == nil {
                let pulse = CABasicAnimation(keyPath: "borderColor")
                pulse.fromValue = alert.cgColor
                pulse.toValue = alert.withAlphaComponent(0.15).cgColor
                pulse.duration = 0.7
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                layer?.add(pulse, forKey: "pulse")
            }
        } else {
            layer?.removeAnimation(forKey: "pulse")
            layer?.borderWidth = 0
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Ikon kecil di ujung atas.
        let tint: NSColor = dot ? .systemRed : (layer?.borderWidth ?? 0) > 0 ? .systemOrange : .white
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: Self.iconSize, weight: .semibold)) {
            let tinted = NSImage(size: image.size, flipped: false) { r in
                image.draw(in: r)
                tint.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: (bounds.width - image.size.width) / 2, y: bounds.maxY - top - image.size.height,
                                   width: image.size.width, height: image.size.height))
        }
        // Teks diputar; mulai tepat di bawah ikon.
        let string = attributed
        let size = string.size()
        let top = bounds.maxY - self.top - Self.iconSize - gap
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        if side == .right {
            // Atas → bawah: putar −90°; tinggi huruf jadi lebar ke kanan, jadi geser setengahnya ke kiri.
            ctx.translateBy(x: (bounds.midX - size.height / 2).rounded(), y: top)
            ctx.rotate(by: -.pi / 2)
        } else {
            // Bawah → atas: putar +90°; tinggi huruf ke kiri, teks berakhir tepat di bawah ikon.
            ctx.translateBy(x: (bounds.midX + size.height / 2).rounded(), y: top - size.width)
            ctx.rotate(by: .pi / 2)
        }
        string.draw(at: .zero)
        ctx.restoreGState()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseStart = NSEvent.mouseLocation
        last = mouseStart
        dragged = false
        menuShown = false
        if clickOnly { return }
        if event.modifierFlags.contains(.control) { menuShown = true; onMenu(); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.dragged, self.mouseStart != nil else { return }
            self.menuShown = true
            self.onMenu()
        }
        hold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    override func rightMouseDown(with event: NSEvent) { if !clickOnly { onMenu() } }

    override func mouseDragged(with event: NSEvent) {
        guard !clickOnly, !menuShown, let start = mouseStart, let prev = last else { return }
        let now = NSEvent.mouseLocation
        if !dragged {
            guard Self.isDrag(from: start, to: now) else { return }
            dragged = true
            hold?.cancel()
            onDragBegan()
            onDragged(now.x - start.x, now.y - start.y)
        } else {
            onDragged(now.x - prev.x, now.y - prev.y)
        }
        last = now
    }

    override func mouseUp(with event: NSEvent) {
        hold?.cancel()
        if clickOnly {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
            mouseStart = nil
            return
        }
        if dragged { onDragEnded() } else if !menuShown { onClick() }
        mouseStart = nil
        last = nil
        dragged = false
        menuShown = false
    }
}

/// Kapsul "Bantu jawab" di samping tab saat merekam.
private final class HelpPill: NSView {
    var onClick: () -> Void = {}
    private let label = NSTextField(labelWithString: "Bantu jawab")
    private let icon = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.cornerRadius = 15
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        icon.contentTintColor = .white
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        for v in [icon, label] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        toolTip = "Saran jawaban dari 45 detik terakhir (⌘⇧8)"
        setAccessibilityRole(.button)
        setAccessibilityLabel("Bantu jawab")
    }

    required init?(coder: NSCoder) { fatalError() }

    var fittingWidth: CGFloat { ceil(11 + 16 + 6 + label.intrinsicContentSize.width + 13) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseUp(with event: NSEvent) { onClick() }
}
