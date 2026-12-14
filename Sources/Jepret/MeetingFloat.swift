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

/// Tombol rekam meeting kecil yang menempel di tepi kiri/kanan layar MacBook, setengah tersembunyi,
/// keluar penuh saat kursor mendekat. Bisa diseret naik-turun; dilepas jauh dari tepi → menempel lagi
/// ke tepi terdekat. Sisi dan tinggi diingat.
/// Berkedip oranye kalau meeting terdeteksi tapi belum direkam, kuning kalau
/// meeting sepertinya sudah selesai tapi rekaman masih jalan.
@MainActor
final class MeetingFloat {
    enum State: Equatable {
        case idle, recording(Date), busy(String)
    }

    enum Side: String { case left, right }

    var onClick: () -> Void = {}
    var onHelp: () -> Void = {}
    /// Durasi pre-record diganti lewat dropdown.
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
    private let clip = NSView()
    private let pill = Pill()
    private let helpPanel: NSPanel
    private let helpPill = Pill()
    private let menuTarget = MenuTarget()
    private(set) var expanded = false
    private var dragging = false
    private var menuOpen = false
    private var collapseWork: DispatchWorkItem?
    private var monitors: [Any] = []

    static let height: CGFloat = 32
    /// Bagian tombol yang tersembunyi di luar tepi saat tidak didekati.
    static let hiddenFraction: CGFloat = 0.6
    /// Jarak kursor (pt) dari tombol yang membuatnya keluar penuh.
    static let nearDistance: CGFloat = 28
    /// Pita atas yang dihindari supaya tidak menutupi tombol merah-kuning-hijau jendela yang dimaksimalkan.
    static let titleBarBand: CGFloat = 56

    /// Bentuk penuh (untuk menaruh panel Bantu jawab).
    var frame: NSRect { frame(expanded: true) }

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

    /// Tinggi 0 (bawah) … 1 (atas) di dalam pita yang boleh ditempati.
    static var heightFraction: Double {
        get {
            if !persist { return testY ?? 0.8 }
            if let v = UserDefaults.standard.object(forKey: "floatEdgeY") as? Double { return min(max(v, 0), 1) }
            if let old = UserDefaults.standard.string(forKey: "floatMeetingOrigin"), let screen = homeScreen() {
                let band = band(on: screen)
                return min(max(Double((NSPointFromString(old).y - band.lowerBound) / max(1, band.upperBound - band.lowerBound)), 0), 1)
            }
            return 0.8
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

    /// Rentang y (titik bawah tombol) yang boleh: di atas Dock, di bawah pita judul jendela.
    static func band(on screen: NSScreen) -> ClosedRange<CGFloat> {
        let v = screen.visibleFrame
        let low = v.minY + 8, high = max(low, v.maxY - titleBarBand - height)
        return low...high
    }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 150, height: Self.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        helpPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: Self.height),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        for p in [panel, helpPanel] {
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
        helpPill.show("Bantu jawab", symbol: "sparkles", fill: NSColor(white: 0.12, alpha: 0.92), alert: nil,
                      tip: "Saran jawaban dari 45 detik terakhir (⌘⇧8)")
        helpPanel.setContentSize(NSSize(width: helpPill.fittingWidth, height: Self.height))
        // Panel = potongan yang terlihat; tombol penuh di dalamnya dipotong di tepi layar.
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.addSubview(pill)
        panel.contentView = clip
        pill.onClick = { [weak self] in
            guard let self else { return }
            if case .busy = self.state { return }
            self.onClick()
        }
        pill.onMenu = { [weak self] in self?.showMenu() }
        pill.onDragBegan = { [weak self] in self?.beginDrag() }
        pill.onDragged = { [weak self] dx, dy in self?.drag(dx: dx, dy: dy) }
        pill.onDragEnded = { [weak self] in self?.endDrag() }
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
            if monitors.isEmpty {
                // Gerak mouse global tidak butuh izin Aksesibilitas (hanya ketikan yang butuh).
                let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
                if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
                    MainActor.assumeIsolated { self?.mouseMoved() }
                }) { monitors.append(g) }
                if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
                    MainActor.assumeIsolated { self?.mouseMoved() }
                    return event
                }) { monitors.append(l) }
            }
            poll()
        } else {
            panel.orderOut(nil)
            tick?.invalidate()
            tick = nil
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
        }
    }

    func set(_ state: State) {
        self.state = state
        render()
        updateHelp()
    }

    // MARK: - Tepi layar

    func frame(expanded full: Bool) -> NSRect {
        guard let screen = Self.homeScreen() else { return panel.frame }
        let width = pill.fittingWidth
        let shown = full ? width : max(34, (width * (1 - Self.hiddenFraction)).rounded())
        let band = Self.band(on: screen)
        let fraction = CGFloat(min(max(Self.heightFraction, 0), 1))
        let y = (band.lowerBound + fraction * (band.upperBound - band.lowerBound)).rounded()
        let v = screen.visibleFrame
        let x = Self.side == .right ? v.maxX - shown : v.minX
        return NSRect(x: x, y: y, width: shown, height: Self.height)
    }

    /// Tempelkan panel ke tepi sesuai sisi, tinggi, dan keadaan keluar/sembunyi.
    func layout(animated: Bool) {
        guard !dragging else { return }
        let target = frame(expanded: expanded)
        let width = pill.fittingWidth
        pill.mirrored = Self.side == .left
        // Kanan: bagian kiri tombol (ikon) yang terlihat. Kiri: tombol dicerminkan, bagian kanan (ikon) yang terlihat.
        pill.frame = NSRect(x: Self.side == .right ? 0 : target.width - width, y: 0, width: width, height: Self.height)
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

    func setExpanded(_ value: Bool, animated: Bool = true) {
        collapseWork?.cancel()
        guard value != expanded else { return }
        expanded = value
        layout(animated: animated)
    }

    /// Mode uji mematikan reaksi kursor supaya gerakan mouse pemakai tidak mengubah hasil.
    var hoverEnabled = true

    static func isDrag(from a: NSPoint, to b: NSPoint) -> Bool { Pill.isDrag(from: a, to: b) }
    var level: NSWindow.Level { panel.level }
    var behavior: NSWindow.CollectionBehavior { panel.collectionBehavior }

    private func mouseMoved() {
        guard hoverEnabled, panel.isVisible, !dragging, !menuOpen else { return }
        let p = NSEvent.mouseLocation
        var zone = panel.frame.insetBy(dx: -Self.nearDistance, dy: -Self.nearDistance / 2)
        if helpPanel.isVisible { zone = zone.union(helpPanel.frame.insetBy(dx: -8, dy: -8)) }
        if zone.contains(p) {
            setExpanded(true)
        } else if expanded, collapseWork == nil || collapseWork!.isCancelled {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.dragging, !self.menuOpen else { return }
                    self.collapseWork = nil
                    self.setExpanded(false)
                }
            }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }
    }

    private func beginDrag() {
        collapseWork?.cancel()
        if !expanded { expanded = true; layout(animated: false) }
        dragging = true
        helpPanel.orderOut(nil)
    }

    private func drag(dx: CGFloat, dy: CGFloat) {
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + dx, y: panel.frame.minY + dy))
    }

    /// Dilepas: tempel ke tepi terdekat (kiri/kanan) layar MacBook, tinggi dijepit ke pita yang boleh.
    func endDrag() {
        dragging = false
        guard let screen = Self.homeScreen() else { return }
        let f = panel.frame
        Self.side = f.midX < screen.frame.midX ? .left : .right
        let band = Self.band(on: screen)
        let y = min(max(f.minY, band.lowerBound), band.upperBound)
        Self.heightFraction = Double((y - band.lowerBound) / max(1, band.upperBound - band.lowerBound))
        layout(animated: true)
    }

    /// Untuk uji: seret panel ke titik tertentu lalu lepas.
    func simulateDrag(to origin: NSPoint) {
        beginDrag()
        drag(dx: origin.x - panel.frame.minX, dy: origin.y - panel.frame.minY)
        endDrag()
    }

    var panelFrame: NSRect { panel.frame }

    /// Bantu jawab: di bawah tombol, menempel di tepi yang sama, hanya saat tombol keluar penuh.
    private func updateHelp() {
        guard case .recording = state, panel.isVisible, expanded, !dragging, let screen = Self.homeScreen() else {
            panel.removeChildWindow(helpPanel)
            helpPanel.orderOut(nil)
            return
        }
        let v = screen.visibleFrame
        let w = helpPanel.frame.width
        let main = frame(expanded: true)
        let y = main.minY - 38 < v.minY ? main.maxY + 6 : main.minY - 38
        helpPanel.setFrameOrigin(NSPoint(x: Self.side == .right ? v.maxX - w : v.minX, y: y))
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
        switch state {
        case .idle:
            let saved = prerollSeconds().map { String(format: "Record Voice Now · %d:%02d", $0 / 60, $0 % 60) }
            pill.show(meetingOn ? saved ?? "Record Voice Now" : "Record Voice Now", symbol: "mic.fill", dropdown: true,
                      fill: NSColor(white: 0.12, alpha: 0.92), alert: meetingOn ? .systemOrange : nil,
                      tip: meetingOn ? "Discord/Meet sedang memakai mic tapi belum direkam — klik untuk mulai (⌘⇧0)"
                                     : "Klik untuk mulai rekam meeting (⌘⇧0). Seret naik-turun untuk pindah.")
        case .recording(let start):
            let s = Int(Date().timeIntervalSince(start))
            let time = s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                                 : String(format: "%d:%02d", s / 60, s % 60)
            pill.show(meetingOn || s < 20 ? time : "\(time) · Selesai? Stop", symbol: "stop.fill",
                      fill: NSColor.systemRed.withAlphaComponent(0.92),
                      alert: meetingOn || s < 20 ? nil : .systemYellow,
                      tip: "Merekam meeting — klik untuk berhenti & rangkum (⌘⇧0)")
        case .busy(let text):
            pill.show(text, symbol: "waveform", fill: NSColor(white: 0.12, alpha: 0.92), alert: nil,
                      tip: "Sedang memproses meeting")
        }
        // Lebar teks berubah (timer, status) → potongan yang terlihat ikut disesuaikan.
        if !dragging, abs(pill.frame.width - pill.fittingWidth) > 0.5 { layout(animated: false) }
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
            pill.layer?.removeAnimation(forKey: "pulse")
            pill.frame = NSRect(x: 0, y: 0, width: pill.fittingWidth, height: Self.height)
            pill.layoutSubtreeIfNeeded()
            guard let rep = pill.bitmapImageRepForCachingDisplay(in: pill.bounds) else { continue }
            pill.cacheDisplay(in: pill.bounds, to: rep)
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
        menuTarget.onPick = { [weak self] seconds in self?.onPrerollChange(seconds) }
        menuOpen = true
        let x = pill.mirrored ? pill.bounds.minX : pill.bounds.maxX - 170
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: pill.bounds.minY - 4), in: pill)
        menuOpen = false
        mouseMoved()
    }
}

private final class MenuTarget: NSObject {
    var onPick: (Double) -> Void = { _ in }
    @objc func pick(_ sender: NSMenuItem) { onPick(Double(sender.tag)) }
    @objc func toggleScreen(_ sender: NSMenuItem) { Meeting.recordScreen.toggle() }
}

/// Isi tombol: ikon + teks di kapsul. Klik = aksi, seret (> ambang) = pindah.
private final class Pill: NSView {
    /// Gerakan kurang dari ini masih dianggap klik.
    static let dragThreshold: CGFloat = 5
    static func isDrag(from a: NSPoint, to b: NSPoint) -> Bool { hypot(b.x - a.x, b.y - a.y) >= dragThreshold }

    var onClick: () -> Void = {}
    var onMenu: () -> Void = {}
    var onDragBegan: () -> Void = {}
    var onDragged: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onDragEnded: () -> Void = {}
    /// Ditempel di tepi kiri: ikon di kanan, panah di kiri (bagian yang terlihat tetap ikon).
    var mirrored = false {
        didSet {
            guard mirrored != oldValue else { return }
            NSLayoutConstraint.deactivate(mirrored ? normal : mirroredSet)
            NSLayoutConstraint.activate(mirrored ? mirroredSet : normal)
        }
    }
    private let chevron = NSImageView()
    private var dropdown = false
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var mouseStart: NSPoint?
    private var last: NSPoint?
    private var dragged = false
    private var normal: [NSLayoutConstraint] = []
    private var mirroredSet: [NSLayoutConstraint] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.borderWidth = 2
        icon.contentTintColor = .white
        label.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        label.textColor = .white
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Opsi rekam meeting")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
        chevron.contentTintColor = NSColor(white: 1, alpha: 0.75)
        for v in [icon, label, chevron] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        normal = [
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
        ]
        mirroredSet = [
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.trailingAnchor.constraint(equalTo: icon.leadingAnchor, constant: -6),
            chevron.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11),
        ]
        NSLayoutConstraint.activate(normal + [
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    var fittingWidth: CGFloat { ceil(10 + 16 + 6 + label.intrinsicContentSize.width + (dropdown ? 34 : 12)) }

    func show(_ text: String, symbol: String, dropdown: Bool = false, fill: NSColor, alert: NSColor?, tip: String) {
        self.dropdown = dropdown
        chevron.isHidden = !dropdown
        label.stringValue = text
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        icon.contentTintColor = symbol == "mic.fill" ? (alert ?? .systemRed) : .white
        layer?.backgroundColor = fill.cgColor
        toolTip = tip
        if let alert {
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
            layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        mouseStart = NSEvent.mouseLocation
        last = mouseStart
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseStart, let prev = last else { return }
        let now = NSEvent.mouseLocation
        if !dragged {
            guard Self.isDrag(from: start, to: now) else { return }
            dragged = true
            onDragBegan()
            onDragged(now.x - start.x, now.y - start.y)
        } else {
            onDragged(now.x - prev.x, now.y - prev.y)
        }
        last = now
    }

    override func mouseUp(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if dragged {
            onDragEnded()
        } else if dropdown, mirrored ? x < bounds.minX + 30 : x > bounds.maxX - 30 {
            onMenu()
        } else {
            onClick()
        }
        mouseStart = nil
        last = nil
        dragged = false
    }
}
