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

/// Tombol rekam meeting kecil yang selalu di atas, bisa digeser, posisinya diingat.
/// Berkedip oranye kalau meeting terdeteksi tapi belum direkam, kuning kalau
/// meeting sepertinya sudah selesai tapi rekaman masih jalan.
@MainActor
final class MeetingFloat {
    enum State: Equatable {
        case idle, recording(Date), busy(String)
    }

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
    private let pill = Pill()
    private let helpPanel: NSPanel
    private let helpPill = Pill()
    private let menuTarget = MenuTarget()
    var frame: NSRect { panel.frame }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "floatMeeting") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "floatMeeting") }
    }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 32),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        helpPanel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: 32),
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
        helpPanel.setContentSize(NSSize(width: helpPill.fittingWidth, height: 32))
        panel.contentView = pill
        pill.onClick = { [weak self] in
            guard let self else { return }
            if case .busy = self.state { return }
            self.onClick()
        }
        pill.onMenu = { [weak self] in self?.showMenu() }
        pill.onMoved = { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(NSStringFromPoint(self.panel.frame.origin), forKey: "floatMeetingOrigin")
        }
        if let saved = UserDefaults.standard.string(forKey: "floatMeetingOrigin") {
            panel.setFrameOrigin(NSPointFromString(saved))
        } else if let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 190, y: screen.visibleFrame.maxY - 52))
        }
        render()
    }

    func setVisible(_ visible: Bool) {
        if visible {
            ensureOnScreen()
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
    }

    func set(_ state: State) {
        self.state = state
        render()
        if case .recording = state, panel.isVisible {
            helpPanel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: panel.frame.minY - 38))
            if helpPanel.parent == nil { panel.addChildWindow(helpPanel, ordered: .above) }
        } else {
            panel.removeChildWindow(helpPanel)
            helpPanel.orderOut(nil)
        }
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
                                     : "Klik untuk mulai rekam meeting (⌘⇧0). Geser untuk pindah posisi.")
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
        let width = pill.fittingWidth
        if abs(panel.frame.width - width) > 0.5 {
            var frame = panel.frame
            frame.size.width = width
            panel.setFrame(frame, display: true)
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
            pill.layer?.removeAnimation(forKey: "pulse")
            pill.frame = NSRect(x: 0, y: 0, width: pill.fittingWidth, height: 32)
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
        menu.popUp(positioning: nil, at: NSPoint(x: pill.bounds.maxX - 170, y: pill.bounds.minY - 4), in: pill)
    }

    private func ensureOnScreen() {
        let frame = panel.frame
        if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }), let screen = NSScreen.main {
            panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 190, y: screen.visibleFrame.maxY - 52))
        }
    }
}

private final class MenuTarget: NSObject {
    var onPick: (Double) -> Void = { _ in }
    @objc func pick(_ sender: NSMenuItem) { onPick(Double(sender.tag)) }
    @objc func toggleScreen(_ sender: NSMenuItem) { Meeting.recordScreen.toggle() }
}

/// Isi tombol: ikon + teks di kapsul. Klik = aksi, seret = pindah.
private final class Pill: NSView {
    var onClick: () -> Void = {}
    var onMoved: () -> Void = {}
    var onMenu: () -> Void = {}
    private let chevron = NSImageView()
    private var dropdown = false
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let glow = CALayer()
    private var dragStart: NSPoint?
    private var dragged = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.borderWidth = 2
        icon.contentTintColor = .white
        label.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        label.textColor = .white
        chevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Pilih durasi Pre-Record")?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
        chevron.contentTintColor = NSColor(white: 1, alpha: 0.75)
        for v in [icon, label, chevron] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -11),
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
        dragStart = NSEvent.mouseLocation
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart, let window else { return }
        let now = NSEvent.mouseLocation
        if !dragged, hypot(now.x - start.x, now.y - start.y) < 3 { return }
        dragged = true
        window.setFrameOrigin(NSPoint(x: window.frame.origin.x + now.x - start.x,
                                      y: window.frame.origin.y + now.y - start.y))
        dragStart = now
    }

    override func mouseUp(with event: NSEvent) {
        if dragged {
            onMoved()
        } else if dropdown, convert(event.locationInWindow, from: nil).x > bounds.maxX - 30 {
            onMenu()
        } else {
            onClick()
        }
        dragStart = nil
    }
}
