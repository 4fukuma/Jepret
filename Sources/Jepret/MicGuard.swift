import AppKit
import AVFoundation
import CoreAudio

// Penjaga Mic: cahaya tipis di tepi semua layar selama ada aplikasi lain (Discord, Meet, Zoom, …)
// yang membuka mikrofon. Redup = mic terbuka tapi sepi; lebih terang = ada suara masuk ke mic.
// Deteksi lewat listener CoreAudio (tanpa polling, tanpa izin tambahan). Level suara dibaca dari
// mic hanya selama cahaya tampil, langsung dibuang (tidak direkam, tidak disimpan).

enum MicGuardSettings {
    enum Thickness: String, CaseIterable { case tipis, sedang
        var line: CGFloat { self == .tipis ? 3 : 5 }
        var label: String { self == .tipis ? "Tipis" : "Sedang" }
    }
    enum Tint: String, CaseIterable { case oranye, merah, kuning
        var label: String { rawValue.capitalized }
        var color: NSColor {
            switch self {
            case .oranye: return NSColor(red: 1.0, green: 0.42, blue: 0.16, alpha: 1)
            case .merah: return NSColor(red: 0.96, green: 0.18, blue: 0.2, alpha: 1)
            case .kuning: return NSColor(red: 1.0, green: 0.74, blue: 0.16, alpha: 1)
            }
        }
    }

    /// Kapan cahaya muncul. Bawaan: hanya saat ada suara, karena Discord tetap membuka mic walau di-mute.
    enum Mode: String, CaseIterable { case suara, selalu
        var label: String { self == .suara ? "Hanya saat ada suara (10 detik terakhir)" : "Selalu saat mic terbuka" }
    }
    static var mode: Mode {
        get { Mode(rawValue: UserDefaults.standard.string(forKey: "micGuardMode") ?? "") ?? .suara }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "micGuardMode") }
    }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "micGuard") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "micGuard") }
    }
    static var thickness: Thickness {
        get { Thickness(rawValue: UserDefaults.standard.string(forKey: "micGuardThickness") ?? "") ?? .tipis }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "micGuardThickness") }
    }
    static var tint: Tint {
        get { Tint(rawValue: UserDefaults.standard.string(forKey: "micGuardTint") ?? "") ?? .oranye }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "micGuardTint") }
    }
    /// Sembunyikan cahaya selama Jepret sendiri merekam (meeting / rekam layar dengan mic).
    static var hideWhileSelfRecording: Bool {
        get { UserDefaults.standard.object(forKey: "micGuardHideSelf") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "micGuardHideSelf") }
    }
}

/// Status mic Discord dari Touchbar Claude (yang punya izin Aksesibilitas untuk membaca tombol Mute Discord).
/// Diterima lewat DistributedNotification `com.touchbarclaude.discordMic`, cadangan file JSON. Basi > 15 dtk.
struct DiscordMicStatus: Equatable {
    enum State: String { case micOn, muted, notInVoice, unknown }
    let state: State
    let time: Date

    static let notification = Notification.Name("com.touchbarclaude.discordMic")
    static let staleAfter: TimeInterval = 15
    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TouchbarClaude/discord-mic.json")
    }

    init(state: State, time: Date) { self.state = state; self.time = time }

    init?(_ info: [AnyHashable: Any]?) {
        guard let raw = info?["state"] as? String, let state = State(rawValue: raw),
              let t = (info?["time"] as? Double) ?? (info?["time"] as? NSNumber)?.doubleValue else { return nil }
        self.init(state: state, time: Date(timeIntervalSince1970: t))
    }

    static func read(from url: URL) -> DiscordMicStatus? {
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return DiscordMicStatus(json)
    }

    var fresh: Bool { Date().timeIntervalSince(time) <= Self.staleAfter && state != .unknown }

    var label: String {
        switch state {
        case .micOn: return "MIC ON"
        case .muted: return "MUTE"
        case .notInVoice: return "tidak di voice"
        case .unknown: return "status tidak terbaca"
        }
    }
}

@MainActor
final class MicGuard {
    /// Nama aplikasi yang sedang memakai mic (selain Jepret). Kosong = tidak ada.
    private(set) var users: [String] = []
    /// PID pemakai mic (untuk uji).
    private(set) var userPIDs: Set<pid_t> = []
    private(set) var deviceName = "-"
    var isActive: Bool { !users.isEmpty }
    var isShowing: Bool { !overlays.isEmpty }
    var meterRunning: Bool { meter.isRunning }
    /// Diisi AppDelegate: apakah Jepret sendiri sedang merekam pakai mic.
    var selfRecording: () -> Bool = { false }
    var onChange: () -> Void = {}
    /// Mode uji: cahaya ikut tertangkap screenshot (aslinya disembunyikan dari rekam/berbagi layar).
    var capturable = false

    private var overlays: [EdgeGlowWindow] = []
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var watchedProcesses: Set<AudioObjectID> = []
    private var running = false
    private let meter = MicLevelMeter()
    private(set) var level: Float = 0
    private var simulated = false
    /// Mic sedang dibuka aplikasi lain (dan Penjaga Mic nyala).
    private(set) var micOpen = false
    /// Mode uji memakai mode sendiri tanpa menimpa pengaturan pemakai.
    var modeOverride: MicGuardSettings.Mode?
    var mode: MicGuardSettings.Mode { modeOverride ?? MicGuardSettings.mode }
    /// Mode "suara": cahaya bertahan selama ini setelah suara terakhir.
    var voiceHold: TimeInterval = 10
    /// Level (0…1, di atas derau ruangan) yang dihitung "ada suara": ±16 dB di atas derau.
    static let voiceThreshold: Float = 0.35
    private(set) var lastVoice: Date?
    private var hideWork: DispatchWorkItem?
    private var screenObserver: NSObjectProtocol?

    // Status Discord dari Touchbar Claude.
    private(set) var discord: DiscordMicStatus?
    private var discordObserver: NSObjectProtocol?
    private var staleWork: DispatchWorkItem?
    /// Mode uji: nama siaran & file sendiri supaya tidak tercampur status asli.
    var discordNotification = DiscordMicStatus.notification
    var discordFile = DiscordMicStatus.file
    /// Mode uji: bundle yang diabaikan (mis. Jepret terpasang yang sedang mengukur level).
    var ignoredBundles: Set<String> = []
    /// Selalu diabaikan: replayd = layanan rekam layar/tangkap suara macOS. Utilitas (mis. Vorssaint) memakainya
    /// untuk menangkap suara app sepanjang hari → cahaya menyala padahal tidak ada app meeting (owner 22 Des).
    static let alwaysIgnored: Set<String> = ["com.apple.replayd"]
    /// Discord sedang membuka mic (menurut CoreAudio).
    private(set) var discordOpen = false
    /// Pemakai mic yang dinilai dengan logika suara/selalu (bukan Discord yang statusnya segar).
    private(set) var fallbackOpen = false
    /// Untuk menu: "Discord: MIC ON (dari Touch Bar)".
    var discordLine: String {
        guard let d = discord, Date().timeIntervalSince(d.time) <= DiscordMicStatus.staleAfter else {
            return "Discord: status Touch Bar tidak ada (pakai deteksi suara)"
        }
        return "Discord: \(d.label) (dari Touch Bar)"
    }
    private var discordOn: Bool { discord?.fresh == true && discord?.state == .micOn }

    // Listener CoreAudio memanggil blok ini di antrean utama.
    private lazy var changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.refresh() }
    }
    private lazy var deviceChanged: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
        MainActor.assumeIsolated { self?.bindDefaultInput(); self?.refresh() }
    }

    func start() {
        guard !running else { return }
        running = true
        addListener(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, deviceChanged)
        if #available(macOS 14.4, *) {
            addListener(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, changed)
        }
        bindDefaultInput()
        discordObserver = DistributedNotificationCenter.default().addObserver(forName: discordNotification, object: nil, queue: .main) { [weak self] note in
            let status = DiscordMicStatus(note.userInfo)
            MainActor.assumeIsolated { if let status { self?.discordChanged(status) } }
        }
        if let saved = DiscordMicStatus.read(from: discordFile) { discord = saved; scheduleStaleCheck() }
        meter.onLevel = { [weak self] value in
            MainActor.assumeIsolated {
                guard let self, !self.simulated else { return }
                self.levelChanged(value)
            }
        }
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isShowing else { return }
                self.hideOverlays(animated: false)
                self.showOverlays()
            }
        }
        refresh()
    }

    func stop() {
        guard running else { return }
        running = false
        removeListener(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, deviceChanged)
        if #available(macOS 14.4, *) {
            removeListener(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList, changed)
        }
        if device != kAudioObjectUnknown { removeListener(device, kAudioDevicePropertyDeviceIsRunningSomewhere, changed) }
        for p in watchedProcesses { removeInputListener(p) }
        watchedProcesses = []
        device = AudioObjectID(kAudioObjectUnknown)
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let discordObserver { DistributedNotificationCenter.default().removeObserver(discordObserver) }
        discordObserver = nil
        staleWork?.cancel()
        meter.stop()
        hideOverlays(animated: false)
        users = []
        onChange()
    }

    /// Pengaturan tampilan berubah dari menu.
    func settingsChanged() {
        if MicGuardSettings.enabled { start() } else { stop() }
        overlays.forEach { $0.apply(thickness: MicGuardSettings.thickness, tint: MicGuardSettings.tint) }
        refresh()
    }

    /// Pindah perangkat input (mis. AirPods dipasang): pantau perangkat bawaan yang baru.
    private func bindDefaultInput() {
        if device != kAudioObjectUnknown { removeListener(device, kAudioDevicePropertyDeviceIsRunningSomewhere, changed) }
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        device = id
        deviceName = Self.name(of: id) ?? "-"
        if id != kAudioObjectUnknown { addListener(id, kAudioDevicePropertyDeviceIsRunningSomewhere, changed) }
        meter.restartIfRunning()
    }

    /// Hitung ulang siapa yang memakai mic. Dipanggil hanya saat CoreAudio memberi tahu ada perubahan.
    func refresh() {
        guard running else { return }
        var names: [String] = []
        var pids: Set<pid_t> = []
        var discordUse = false, otherUse = false
        if #available(macOS 14.4, *) {
            let processes = Self.processObjects()
            // Pasang listener "mulai/berhenti pakai mic" di tiap proses yang baru muncul.
            for p in processes where !watchedProcesses.contains(p) {
                addListener(p, kAudioProcessPropertyIsRunningInput, changed)
                watchedProcesses.insert(p)
            }
            for p in watchedProcesses.subtracting(processes) {
                removeInputListener(p)
                watchedProcesses.remove(p)
            }
            for p in processes where Self.flag(p, kAudioProcessPropertyIsRunningInput) {
                // Jepret sendiri (meeting, meter level) tidak dihitung.
                guard let pid = Self.pid(of: p), pid != getpid() else { continue }
                let bundle = Self.bundleID(p)
                if let bundle, ignoredBundles.contains(bundle) || Self.alwaysIgnored.contains(bundle) { continue }
                pids.insert(pid)
                if bundle?.lowercased().hasPrefix("com.hnc.discord") == true { discordUse = true } else { otherUse = true }
                let name = Self.appName(pid: pid, bundle: bundle)
                if !names.contains(name) { names.append(name) }
            }
        } else if device != kAudioObjectUnknown, Self.flag(device, kAudioDevicePropertyDeviceIsRunningSomewhere) {
            // macOS < 14.4: tidak bisa membedakan pemakai, jadi meter tidak dinyalakan (meter sendiri akan
            // membuat perangkat terus "running" → cahaya tidak pernah hilang).
            names = ["aplikasi lain"]
            otherUse = true
        }
        let changedUsers = names != users
        users = names
        userPIDs = pids
        let allowed = MicGuardSettings.enabled && !(MicGuardSettings.hideWhileSelfRecording && selfRecording())
        discordOpen = discordUse
        // Discord dengan status segar dari Touch Bar mengikuti status itu persis; selain itu logika suara/selalu.
        fallbackOpen = allowed && (otherUse || (discordUse && discord?.fresh != true))
        micOpen = allowed && (!names.isEmpty || discordOn)
        if micOpen {
            // Meter hidup hanya SETELAH aplikasi lain membuka mic (dan perlu: suara/kecerahan), mati begitu mereka berhenti.
            if #available(macOS 14.4, *), fallbackOpen || discordOn { meter.start() } else { meter.stop(); level = 0 }
            applyGlow()
        } else {
            meter.stop()
            level = 0
            lastVoice = nil
            hideWork?.cancel()
            if !overlays.isEmpty { hideOverlays(animated: true) }
        }
        if changedUsers { onChange() }
    }

    private var voiceRecent: Bool { lastVoice.map { Date().timeIntervalSince($0) < voiceHold } ?? false }

    /// Cahaya yang seharusnya: Discord MIC ON (dari Touch Bar) → nyala walau diam; MUTE/tidak di voice → tidak
    /// dihitung; pemakai lain (atau Discord tanpa status) → selalu / hanya saat ada suara sesuai mode.
    var glowWanted: Bool {
        guard micOpen else { return false }
        return discordOn || (fallbackOpen && (mode == .selalu || voiceRecent))
    }

    private func applyGlow() {
        if glowWanted {
            if overlays.isEmpty { showOverlays(); onChange() }
            // Menyala hanya karena suara barusan → cek lagi tepat saat jedanya habis.
            if !discordOn, mode == .suara, let last = lastVoice {
                hideWork?.cancel()
                let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.applyGlow() } }
                hideWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + max(0.05, voiceHold - Date().timeIntervalSince(last) + 0.05), execute: work)
            }
        } else if !overlays.isEmpty {
            hideOverlays(animated: true)
            onChange()
        }
    }

    private func discordChanged(_ status: DiscordMicStatus) {
        let changed = status.state != discord?.state || discord?.fresh != true
        discord = status
        scheduleStaleCheck()
        if changed { refresh(); onChange() }
    }

    /// Tidak ada detak baru dari Touch Bar selama 15 dtk → coba file cadangan, lalu kembali ke logika suara.
    private func scheduleStaleCheck() {
        staleWork?.cancel()
        guard let d = discord else { return }
        let wait = max(0.2, DiscordMicStatus.staleAfter - Date().timeIntervalSince(d.time) + 0.1)
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let saved = DiscordMicStatus.read(from: self.discordFile), saved.time > (self.discord?.time ?? .distantPast) {
                    self.discord = saved
                    self.scheduleStaleCheck()
                }
                self.refresh()
                self.onChange()
            }
        }
        staleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    /// Untuk uji: anggap siaran Touch Bar ini baru diterima.
    func receiveDiscord(_ status: DiscordMicStatus) { discordChanged(status) }

    private func levelChanged(_ value: Float) {
        level = value
        overlays.forEach { $0.setLevel(value) }
        guard micOpen, value >= Self.voiceThreshold else { return }
        lastVoice = Date()
        // Menyala (kalau logika suara berlaku) dan otomatis mati lagi setelah `voiceHold` detik sepi.
        applyGlow()
    }

    /// Untuk uji: anggap ada suara masuk setinggi `value` (0…1).
    func simulateLevel(_ value: Float) {
        simulated = true
        meter.stop()
        levelChanged(value)
    }

    private func showOverlays() {
        overlays = NSScreen.screens.map { screen in
            let w = EdgeGlowWindow(screen: screen, thickness: MicGuardSettings.thickness, tint: MicGuardSettings.tint)
            if !capturable { w.sharingType = .none }   // tidak ikut terlihat saat berbagi layar / rekam layar
            w.setLevel(level)
            w.fadeIn()
            return w
        }
    }

    private func hideOverlays(animated: Bool) {
        let old = overlays
        overlays = []
        old.forEach { $0.fadeOut(animated: animated) }
    }

    // MARK: - CoreAudio

    private func addListener(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ block: @escaping AudioObjectPropertyListenerBlock) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(object, &address, DispatchQueue.main, block)
    }

    private func removeListener(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ block: @escaping AudioObjectPropertyListenerBlock) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(object, &address, DispatchQueue.main, block)
    }

    private func removeInputListener(_ process: AudioObjectID) {
        if #available(macOS 14.4, *) { removeListener(process, kAudioProcessPropertyIsRunningInput, changed) }
    }

    @available(macOS 14.4, *)
    private static func processObjects() -> Set<AudioObjectID> {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Set(ids)
    }

    private static func flag(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    @available(macOS 14.4, *)
    private static func pid(of process: AudioObjectID) -> pid_t? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    @available(macOS 14.4, *)
    private static func bundleID(_ process: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func name(of device: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    /// Nama aplikasi dari bundle .app terluar proses itu: ".../Discord.app/.../Discord Helper.app/..." → "Discord".
    /// Pakai proc_pidpath (info proses publik), tanpa izin tambahan.
    static func appName(pid: pid_t, bundle: String?) -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            let path = String(cString: buffer)
            if let r = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app") : nil) {
                let appPath = String(path[..<r.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let url = URL(fileURLWithPath: "/" + appPath)
                return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            }
        }
        var name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? bundle ?? "PID \(pid)"
        if let r = name.range(of: " Helper") { name = String(name[..<r.lowerBound]) }
        return name
    }
}

/// Cahaya tepi untuk satu layar: garis tipis + glow lembut ke dalam ±12 pt. Tembus klik, semua Spaces,
/// di atas aplikasi layar penuh. Redup saat sepi, lebih terang saat ada suara.
final class EdgeGlowWindow: NSWindow {
    private let root = CALayer()
    private let line = CAShapeLayer()
    private var glows: [CAGradientLayer] = []
    static let glowDepth: CGFloat = 12
    /// Kecerahan: mic terbuka tapi sepi … suara keras.
    static let quiet: Float = 0.5
    static let loud: Float = 1.0

    init(screen: NSScreen, thickness: MicGuardSettings.Thickness, tint: MicGuardSettings.Tint) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        alphaValue = 0
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer?.addSublayer(root)
        contentView = view
        setFrame(screen.frame, display: false)
        root.frame = view.bounds
        root.addSublayer(line)
        for _ in 0..<4 {
            let g = CAGradientLayer()
            root.addSublayer(g)
            glows.append(g)
        }
        apply(thickness: thickness, tint: tint)
    }

    func apply(thickness: MicGuardSettings.Thickness, tint: MicGuardSettings.Tint) {
        let b = root.bounds
        let w = thickness.line
        let color = tint.color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.frame = b
        line.path = CGPath(rect: b.insetBy(dx: w / 2, dy: w / 2), transform: nil)
        line.lineWidth = w
        line.fillColor = nil
        line.strokeColor = color.withAlphaComponent(0.95).cgColor
        let d = Self.glowDepth + w
        let strong = color.withAlphaComponent(0.42).cgColor, clear = color.withAlphaComponent(0).cgColor
        // bawah, atas, kiri, kanan: tiap gradien memudar ke arah dalam layar.
        let specs: [(CGRect, CGPoint, CGPoint)] = [
            (CGRect(x: 0, y: 0, width: b.width, height: d), CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1)),
            (CGRect(x: 0, y: b.height - d, width: b.width, height: d), CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0)),
            (CGRect(x: 0, y: 0, width: d, height: b.height), CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)),
            (CGRect(x: b.width - d, y: 0, width: d, height: b.height), CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)),
        ]
        for (g, spec) in zip(glows, specs) {
            g.frame = spec.0
            g.startPoint = spec.1
            g.endPoint = spec.2
            g.colors = [strong, clear]
        }
        CATransaction.commit()
    }

    /// 0 (sepi) … 1 (suara keras) → kecerahan redup … terang, berubah halus.
    func setLevel(_ value: Float) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        root.opacity = Self.quiet + (Self.loud - Self.quiet) * min(max(value, 0), 1)
        CATransaction.commit()
    }

    func fadeIn() {
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.3
            animator().alphaValue = 1
        }
    }

    func fadeOut(animated: Bool) {
        guard animated else { orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.3
            animator().alphaValue = 0
        }, completionHandler: { [self] in orderOut(nil) })
    }
}

/// Membaca kekerasan suara mic (RMS) untuk kecerahan cahaya. Sampel langsung dibuang:
/// tidak ada file, tidak ada buffer yang disimpan.
final class MicLevelMeter: @unchecked Sendable {
    var onLevel: (@Sendable (Float) -> Void)?
    private var engine: AVAudioEngine?
    private var smoothed: Float = 0
    /// Derau dasar ruangan (dB): turun cepat ke yang paling sepi, naik pelan.
    private var floor: Float?
    private var lastSent = Date.distantPast
    private var configObserver: NSObjectProtocol?
    var isRunning: Bool { engine != nil }

    func start() {
        guard engine == nil else { return }
        // Tanpa izin mikrofon: cahaya tetap tampil (redup), hanya tanpa reaksi suara.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { return }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            self?.measure(buffer)
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            NSLog("Jepret: meter mic gagal: %@", error.localizedDescription)
            return
        }
        self.engine = engine
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            self?.restartIfRunning()
        }
    }

    func stop() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        smoothed = 0
        floor = nil
    }

    func restartIfRunning() {
        guard engine != nil else { return }
        stop()
        start()
    }

    /// Seberapa jauh suara di atas derau ruangan: +8 dB (sepi) … +30 dB (bicara) → 0…1,
    /// naik cepat turun pelan. Maks. ±12× per detik ke layar.
    private func measure(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        let db = 10 * log10(max(sum / Float(buffer.frameLength), 1e-10))
        let base = floor.map { db < $0 ? db : $0 + (db - $0) * 0.0005 } ?? db
        floor = base
        let target = Self.level(above: db - base)
        smoothed = target > smoothed ? target : smoothed * 0.8 + target * 0.2
        let now = Date()
        guard now.timeIntervalSince(lastSent) > 0.08 else { return }
        lastSent = now
        let value = smoothed
        DispatchQueue.main.async { [weak self] in self?.onLevel?(value) }
    }

    static func level(above noise: Float) -> Float { min(max((noise - 8) / 22, 0), 1) }
}
