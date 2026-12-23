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
    private let meeting = MeetingRecorder()
    private var meetingHotKey: HotKey?
    private var meetingBusy = false
    private let meetingFloat = MeetingFloat()
    private var floatItem: NSMenuItem!
    private var screenItem: NSMenuItem!
    private let micGuard = MicGuard()
    private let micMenu = NSMenu()
    private let helpPanel = HelpPanel()
    private var helpHotKey: HotKey?
    private var helpBusy = false
    private var loginItem: NSMenuItem!
    private let panel = ControlPanel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        showIdleIcon()

        // Klik ikon = panel kartu; menu ini hanya pengaturan (tombol Pengaturan di panel / klik kanan ikon).
        menu = NSMenu()
        menu.delegate = self
        func add(_ title: String, _ symbol: String, _ action: Selector?) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
            return item
        }
        let header = NSMenuItem.sectionHeader(title: "Meeting")
        menu.addItem(header)
        screenItem = add("Rekam layar juga saat meeting", "rectangle.on.rectangle", #selector(toggleMeetingScreen))
        screenItem.toolTip = "Saat rekam meeting, tampilan utama ikut direkam ke layar.mp4 + gambar kunci untuk rangkuman Claude"
        floatItem = add("Tombol meeting melayang", "rectangle.portrait.righthalf.filled", #selector(toggleFloat))
        _ = add("Proses ulang meeting…", "arrow.clockwise", #selector(reprocessMeeting))
        _ = add("Atur API key Anthropic…", "key", #selector(setAPIKey))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "Umum"))
        let mic = add("Penjaga Mic", "shield.lefthalf.filled", nil)
        mic.submenu = micMenu
        loginItem = add("Buka saat login", "power.circle", #selector(toggleLogin))
        _ = add("Perbaiki izin Rekam Layar…", "lock.shield", #selector(openPermission))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Keluar Jepret", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quit)
        panel.settingsMenu = menu
        panel.state = { [weak self] in self?.panelState() ?? ControlPanel.State() }
        panel.onAction = { [weak self] action in self?.panelAction(action) }
        showIdle()

        // ⌘9 = shortcut Lightshot di Mac ini (dibaca dari pengaturannya), jadi kebiasaan lama tetap jalan.
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey)) { [weak self] in
            self?.capture.start()
        }
        // ⌘⇧9 = rekam layar; tekan lagi untuk berhenti.
        recordHotKey = HotKey(keyCode: UInt32(kVK_ANSI_9), modifiers: UInt32(cmdKey | shiftKey)) { [weak self] in
            self?.toggleRecord()
        }
        // ⌘⇧0 = rekam meeting (suara saja); tekan lagi untuk berhenti lalu dirangkum.
        meetingHotKey = HotKey(keyCode: UInt32(kVK_ANSI_0), modifiers: UInt32(cmdKey | shiftKey)) { [weak self] in
            self?.toggleMeeting()
        }
        capture.onRecordingChange = { [weak self] recording in self?.recordingChanged(recording) }
        meetingFloat.onClick = { [weak self] in self?.toggleMeeting() }
        meetingFloat.onHelp = { [weak self] in self?.helpMeeting() }
        meetingFloat.onCancel = { [weak self] in self?.cancelMeeting() }
        meetingFloat.onMeetingChange = { [weak self] _ in self?.updateStandby() }
        meetingFloat.onPrerollChange = { [weak self] seconds in
            let old = Meeting.prerollSeconds
            Meeting.prerollSeconds = seconds
            self?.meeting.prerollChanged(from: old)
            self?.updateStandby()
        }
        meetingFloat.prerollSeconds = { [weak self] in
            self?.meeting.standbySince.map { min(Int(Date().timeIntervalSince($0)), Int(Meeting.prerollSeconds)) }
        }
        meetingFloat.setVisible(MeetingFloat.enabled)
        micGuard.selfRecording = { [weak self] in
            guard let self else { return false }
            return self.meeting.isRecording || self.capture.recorder.isRecording
        }
        micGuard.onChange = { [weak self] in self?.buildMicMenu() }
        if MicGuardSettings.enabled { micGuard.start() }
        buildMicMenu()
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
        floatItem.state = MeetingFloat.enabled ? .on : .off
        screenItem.state = Meeting.recordScreen ? .on : .off
        buildMicMenu()
    }

    // MARK: - Penjaga Mic

    private func buildMicMenu() {
        micMenu.removeAllItems()
        func item(_ title: String, _ on: Bool, _ action: Selector, tag: Int = 0) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.tag = tag
            i.state = on ? .on : .off
            micMenu.addItem(i)
        }
        let lit = micGuard.isShowing ? "cahaya menyala" : MicGuardSettings.mode == .suara ? "sepi, cahaya mati" : "cahaya mati"
        let status = NSMenuItem(title: micGuard.isActive ? "Mic dibuka: \(micGuard.users.joined(separator: ", ")) (\(lit))"
                                                         : "Mic tidak dibuka aplikasi lain", action: nil, keyEquivalent: "")
        status.isEnabled = false
        micMenu.addItem(status)
        let discordStatus = NSMenuItem(title: micGuard.discordLine, action: nil, keyEquivalent: "")
        discordStatus.isEnabled = false
        micMenu.addItem(discordStatus)
        let device = NSMenuItem(title: "Perangkat: \(micGuard.deviceName)", action: nil, keyEquivalent: "")
        device.isEnabled = false
        micMenu.addItem(device)
        micMenu.addItem(.separator())
        item("Nyala (cahaya di tepi layar saat mic aktif)", MicGuardSettings.enabled, #selector(toggleMicGuard))
        micMenu.addItem(.separator())
        for (i, m) in MicGuardSettings.Mode.allCases.enumerated() {
            item(m.label, MicGuardSettings.mode == m, #selector(pickMicMode(_:)), tag: i)
        }
        micMenu.addItem(.separator())
        for (i, t) in MicGuardSettings.Thickness.allCases.enumerated() {
            item(t.label, MicGuardSettings.thickness == t, #selector(pickMicThickness(_:)), tag: i)
        }
        micMenu.addItem(.separator())
        for (i, t) in MicGuardSettings.Tint.allCases.enumerated() {
            item(t.label, MicGuardSettings.tint == t, #selector(pickMicTint(_:)), tag: i)
        }
        micMenu.addItem(.separator())
        item("Sembunyikan saat Jepret sendiri merekam", MicGuardSettings.hideWhileSelfRecording, #selector(toggleMicHideSelf))
    }

    @objc private func toggleMicGuard() { MicGuardSettings.enabled.toggle(); micGuard.settingsChanged(); buildMicMenu() }
    @objc private func pickMicMode(_ sender: NSMenuItem) {
        MicGuardSettings.mode = MicGuardSettings.Mode.allCases[sender.tag]; micGuard.refresh(); buildMicMenu()
    }
    @objc private func pickMicThickness(_ sender: NSMenuItem) {
        MicGuardSettings.thickness = MicGuardSettings.Thickness.allCases[sender.tag]; micGuard.settingsChanged(); buildMicMenu()
    }
    @objc private func pickMicTint(_ sender: NSMenuItem) {
        MicGuardSettings.tint = MicGuardSettings.Tint.allCases[sender.tag]; micGuard.settingsChanged(); buildMicMenu()
    }
    @objc private func toggleMicHideSelf() { MicGuardSettings.hideWhileSelfRecording.toggle(); micGuard.refresh(); buildMicMenu() }

    @objc private func toggleMeetingScreen() { Meeting.recordScreen.toggle() }

    // MARK: - Panel kartu

    /// Klik kiri = panel kartu; klik kanan / Ctrl-klik = menu pengaturan.
    @objc private func statusClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            panel.close()
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
            return
        }
        panel.toggle(below: statusItem.button)
    }

    private func panelState() -> ControlPanel.State {
        var s = ControlPanel.State()
        s.screenSince = capture.recorder.isRecording ? (capture.recorder.startedAt ?? Date()) : nil
        s.meetingSince = meeting.isRecording ? (meeting.startedAt ?? Date()) : nil
        if meetingBusy {
            let t = statusItem.button?.title.trimmingCharacters(in: .whitespaces) ?? ""
            s.meetingBusy = "Memproses: " + (t.isEmpty ? "…" : t)
        }
        s.meetingDetected = MeetingFloat.enabled && meetingFloat.meetingOn
        if !MicGuardSettings.enabled {
            (s.micLine, s.micTone) = ("Mati", .off)
        } else if micGuard.isActive {
            let lit = micGuard.isShowing ? "cahaya menyala" : "sepi"
            (s.micLine, s.micTone) = ("Mic dibuka: \(micGuard.users.joined(separator: ", ")), \(lit)", .warn)
        }
        return s
    }

    private func panelAction(_ action: ControlPanel.Action) {
        switch action {
        case .shot: takeShot()
        case .record, .recordFace:
            if capture.recorder.isRecording { stopRecord(); return }
            RecordSettings.camera = action == .recordFace
            startRecord()
        case .meeting: toggleMeeting()
        case .openRecordings: openRecordings()
        case .openMeetings: openMeetings()
        case .quit: NSApp.terminate(nil)
        }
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
        micGuard.refresh()
        if recording {
            showRecording(symbol: "record.circle.fill", tip: "Klik untuk berhenti merekam (⌘⇧9)",
                          stop: #selector(stopRecord)) { [weak self] in self?.capture.recorder.startedAt }
        } else {
            showIdle()
        }
    }

    private var startedAt: () -> Date? = { nil }

    private func showRecording(symbol: String, tip: String, stop: Selector, startedAt: @escaping () -> Date?) {
        recordTimer?.invalidate()
        self.startedAt = startedAt
        panel.close()
        statusItem.menu = nil
        statusItem.button?.target = self
        statusItem.button?.action = stop
        statusItem.button?.sendAction(on: [.leftMouseUp])
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(paletteColors: [.systemRed]))
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.toolTip = tip
        updateTimer()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTimer() }
        }
    }

    private func showIdle() {
        recordTimer?.invalidate()
        recordTimer = nil
        statusItem.menu = nil
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        statusItem.button?.toolTip = "Jepret: klik untuk panel, klik kanan untuk pengaturan"
        showIdleIcon()
    }

    private func updateTimer() {
        guard let start = startedAt() else { return }
        let s = Int(Date().timeIntervalSince(start))
        statusItem.button?.title = s >= 3600 ? String(format: " %d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                                             : String(format: " %d:%02d", s / 60, s % 60)
    }

    // MARK: - Meeting

    @objc private func toggleMeeting() {
        if meeting.isRecording { stopMeeting(); return }
        guard !capture.recorder.isRecording, !meetingBusy else { return }
        Task { @MainActor in
            do {
                try await meeting.start(recordScreen: Meeting.recordScreen)
                let n = meeting.screenLabels.count
                let what = !meeting.screenRecording ? "meeting" : n > 1 ? "meeting + \(n) layar" : "meeting + layar"
                showRecording(symbol: "mic.circle.fill", tip: "Merekam \(what) — klik untuk berhenti & rangkum (⌘⇧0)",
                              stop: #selector(stopMeeting)) { [weak self] in self?.meeting.startedAt }
                meetingFloat.set(.recording(meeting.startedAt ?? Date()))
                micGuard.refresh()
                // ⌘⇧8 hanya terdaftar selama merekam supaya tidak mengganggu aplikasi lain.
                helpHotKey = HotKey(keyCode: UInt32(kVK_ANSI_8), modifiers: UInt32(cmdKey | shiftKey)) { [weak self] in
                    self?.helpMeeting()
                }
                if !meeting.micEnabled {
                    let a = NSAlert()
                    a.messageText = "Mikrofon tidak ikut direkam"
                    a.informativeText = "Izin mikrofon untuk Jepret belum diberikan, jadi hanya suara peserta yang terekam. Aktifkan di Pengaturan Sistem → Privasi & Keamanan → Mikrofon untuk meeting berikutnya."
                    NSApp.activate(ignoringOtherApps: true)
                    a.runModal()
                }
            } catch {
                Permission.handle(error)
            }
        }
    }

    @objc private func stopMeeting() {
        helpHotKey = nil
        Task { @MainActor in
            guard let folder = await meeting.stop() else { showIdle(); meetingFloat.set(.idle); return }
            showIdle()
            micGuard.refresh()
            processMeeting(folder)
            updateStandby()
        }
    }

    /// "✕ Batal": konfirmasi dulu; kalau ya, rekaman dihentikan tanpa transkrip/rangkuman dan foldernya ke Trash.
    private func cancelMeeting() {
        guard meeting.isRecording else { return }
        let alert = MeetingCancel.alert()
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn, meeting.isRecording else { return }
        helpHotKey = nil
        Task { @MainActor in
            do {
                let trashed = try await meeting.discard()
                NSLog("Jepret: rekaman meeting dibatalkan → %@", trashed?.path ?? "-")
            } catch {
                NSLog("Jepret: gagal memindahkan rekaman ke Trash: %@", error.localizedDescription)
                let a = NSAlert()
                a.messageText = "Rekaman dihentikan, tapi gagal dipindah ke Trash"
                a.informativeText = error.localizedDescription + "\n\nFilenya masih di folder meeting."
                NSApp.activate(ignoringOtherApps: true)
                a.runModal()
            }
            showIdle()
            meetingFloat.set(.idle)
            micGuard.refresh()
            updateStandby()
        }
    }

    /// Pre-record jalan hanya selama meeting terdeteksi. Suaranya di memori saja dan dibuang kalau tidak direkam.
    private func updateStandby() {
        Task { @MainActor in
            guard !meeting.isRecording else { return }
            if Meeting.prerollSeconds > 0, MeetingFloat.enabled, meetingFloat.meetingOn {
                do { try await meeting.startStandby() } catch { NSLog("Jepret: pre-record gagal: %@", error.localizedDescription) }
            } else {
                await meeting.stopStandby()
            }
        }
    }

    private func helpMeeting() {
        guard meeting.isRecording, !helpBusy else { return }
        guard KeyStore.anthropicKey != nil || KeyStore.askAndSave() else { return }
        helpBusy = true
        helpPanel.show(near: meetingFloat.frame, status: "Mendengarkan…")
        Task { @MainActor in
            defer { helpBusy = false }
            let audio = await meeting.recentAudio()
            let window = Int(MeetingHelper.window * Meeting.sampleRate)
            do {
                try await MeetingHelper.respond(others: Array(audio.others.suffix(window)), mine: Array(audio.mine.suffix(window))) { text in
                    DispatchQueue.main.async { [weak self] in self?.helpPanel.set(status: text) }
                } onText: { text in
                    DispatchQueue.main.async { [weak self] in self?.helpPanel.set(answer: text) }
                }
            } catch {
                helpPanel.set(error: error.localizedDescription)
            }
        }
    }

    private func processMeeting(_ folder: URL) {
        var summarize = true
        if KeyStore.anthropicKey == nil {
            summarize = KeyStore.askAndSave()
        }
        meetingBusy = true
        statusItem.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Memproses meeting")
        statusItem.button?.imagePosition = .imageLeading
        statusItem.button?.title = " Transkrip…"
        meetingFloat.set(.busy("Transkrip…"))
        Task { @MainActor in
            defer { meetingBusy = false; showIdleIcon(); meetingFloat.set(.idle) }
            do {
                let url = try await MeetingProcessor.process(folder: folder, summarize: summarize) { text in
                    DispatchQueue.main.async { [weak self] in
                        self?.statusItem.button?.title = " " + text
                        self?.meetingFloat.set(.busy(text))
                    }
                }
                NSSound(named: "Glass")?.play()
                NSWorkspace.shared.open(url)
            } catch {
                NSLog("Jepret: proses meeting gagal: %@", error.localizedDescription)
                let a = NSAlert()
                a.messageText = "Rangkuman meeting gagal"
                a.informativeText = error.localizedDescription + "\n\nRekaman suaranya aman di folder meeting. Coba lagi lewat menu → Proses ulang meeting…"
                a.addButton(withTitle: "Buka folder")
                a.addButton(withTitle: "Tutup")
                NSApp.activate(ignoringOtherApps: true)
                if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(folder) }
            }
        }
    }

    @objc private func reprocessMeeting() {
        guard !meetingBusy, !meeting.isRecording else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = Meeting.baseFolder
        panel.message = "Pilih folder meeting yang mau ditranskrip & dirangkum ulang"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        processMeeting(url)
    }

    @objc private func openMeetings() { NSWorkspace.shared.open(Meeting.baseFolder) }

    @objc private func setAPIKey() { _ = KeyStore.askAndSave() }

    @objc private func toggleFloat() {
        MeetingFloat.enabled.toggle()
        meetingFloat.setVisible(MeetingFloat.enabled)
        updateStandby()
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
