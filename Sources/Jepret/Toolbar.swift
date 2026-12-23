import AppKit

/// Bar alat di bawah area pilihan, mirip Lightshot.
final class Toolbar: NSView {
    private weak var overlay: OverlayView?
    private var toolButtons: [(Tool, NSButton)] = []
    private var swatches: [Swatch] = []
    private let widthLabel = NSTextField(labelWithString: "")
    private let stack = NSStackView()

    static let palette: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .black, .white]

    init(overlay: OverlayView) {
        self.overlay = overlay
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 0.94).cgColor

        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 6, bottom: 5, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        if overlay.mode == .record {
            buildRecordControls()
            return
        }

        let tools: [(Tool, String, String)] = [
            (.select, "cursorarrow", "Pilih / geser area (V)"),
            (.pen, "pencil", "Pena (P)"),
            (.line, "line.diagonal", "Garis (L)"),
            (.arrow, "arrow.up.right", "Panah (A)"),
            (.rect, "rectangle", "Kotak (R)"),
            (.marker, "highlighter", "Stabilo (M)"),
            (.text, "textformat", "Teks (T)"),
            (.sensor, "eye.slash", "Sensor (S): tarik kotak untuk menyamarkan data. Tekan S lagi untuk ganti gaya"),
        ]
        for (tool, symbol, tip) in tools {
            let b = iconButton(symbol, tip, #selector(pickTool(_:)))
            toolButtons.append((tool, b))
            stack.addArrangedSubview(b)
        }
        let style = iconButton(SensorStyle.saved.symbol, "", #selector(pickSensorStyle(_:)))
        style.widthAnchor.constraint(equalToConstant: 22).isActive = true
        styleButton = style
        stack.addArrangedSubview(style)
        stack.addArrangedSubview(iconButton("wand.and.stars",
            "Sensor otomatis: cari email, nomor telepon, dan angka panjang (≥8 digit, mis. NIK/rekening) lalu sensor. Saran bergaris oranye; klik + Delete untuk buang",
            #selector(autoSensor)))

        stack.addArrangedSubview(separator())
        for c in Toolbar.palette {
            let s = Swatch(color: c) { [weak self] in self?.overlay?.color = c }
            swatches.append(s)
            stack.addArrangedSubview(s)
        }

        stack.addArrangedSubview(separator())
        widthLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        widthLabel.textColor = NSColor(white: 0.85, alpha: 1)
        widthLabel.toolTip = "Tebal garis — scroll mouse untuk ubah"
        widthLabel.alignment = .center
        widthLabel.widthAnchor.constraint(equalToConstant: 34).isActive = true
        stack.addArrangedSubview(widthLabel)

        stack.addArrangedSubview(separator())
        stack.addArrangedSubview(iconButton("arrow.uturn.backward", "Urungkan (⌘Z)", #selector(undo)))
        stack.addArrangedSubview(iconButton("doc.on.doc", "Salin ke clipboard (⌘C / Enter)", #selector(copyShot)))
        stack.addArrangedSubview(iconButton("square.and.arrow.down", "Simpan… (⌘S)", #selector(saveShot)))
        stack.addArrangedSubview(iconButton("xmark", "Batal (Esc)", #selector(close)))

        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    // Klik di sela tombol jangan sampai memulai seleksi baru di belakangnya.
    override func mouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) { overlay?.scrollWheel(with: event) }

    // MARK: - Mode rekam

    private var styleButton: NSButton?
    private var audioButton: NSButton?
    private var qualityButton: NSButton?
    private var fpsButton: NSButton?
    private var cameraButton: NSButton?

    private func buildRecordControls() {
        let audio = iconButton(RecordSettings.audio.symbol, RecordSettings.audio.hint, #selector(cycleAudio))
        audio.image = RecordSettings.audio.image()
        audio.toolTip = RecordSettings.audio.hint + " — klik untuk ganti"
        audioButton = audio
        stack.addArrangedSubview(audio)

        let quality = NSButton(title: RecordSettings.quality.label, target: self, action: #selector(cycleQuality))
        quality.isBordered = false
        quality.font = .systemFont(ofSize: 12, weight: .semibold)
        quality.contentTintColor = NSColor(white: 0.92, alpha: 1)
        quality.toolTip = RecordSettings.quality.hint + " — klik untuk ganti"
        quality.widthAnchor.constraint(equalToConstant: 62).isActive = true
        quality.heightAnchor.constraint(equalToConstant: 28).isActive = true
        qualityButton = quality
        stack.addArrangedSubview(quality)

        let fps = NSButton(title: "\(RecordSettings.fps)fps", target: self, action: #selector(cycleFPS))
        fps.isBordered = false
        fps.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        fps.contentTintColor = NSColor(white: 0.92, alpha: 1)
        fps.toolTip = "Frame per detik: 30 (hemat) atau 60 (lebih halus, ±1,4× lebih besar) — klik untuk ganti"
        fps.widthAnchor.constraint(equalToConstant: 46).isActive = true
        fps.heightAnchor.constraint(equalToConstant: 28).isActive = true
        fpsButton = fps
        stack.addArrangedSubview(fps)

        let cam = iconButton("video.fill", "", #selector(toggleCamera))
        cameraButton = cam
        stack.addArrangedSubview(cam)
        updateCameraButton()

        stack.addArrangedSubview(separator())

        let rec = NSButton(title: "  Rekam", target: self, action: #selector(startRecording))
        rec.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Rekam")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))
        rec.imagePosition = .imageLeading
        rec.isBordered = false
        rec.font = .systemFont(ofSize: 13, weight: .semibold)
        rec.contentTintColor = .white
        rec.wantsLayer = true
        rec.layer?.backgroundColor = NSColor.systemRed.cgColor
        rec.layer?.cornerRadius = 6
        rec.toolTip = "Mulai rekam (Enter). Berhenti: ⌘⇧9 atau klik ikon merah di menu bar"
        rec.widthAnchor.constraint(equalToConstant: 84).isActive = true
        rec.heightAnchor.constraint(equalToConstant: 28).isActive = true
        stack.addArrangedSubview(rec)

        stack.addArrangedSubview(iconButton("xmark", "Batal (Esc)", #selector(close)))
    }

    @objc private func cycleAudio() {
        RecordSettings.audio = RecordSettings.audio.next
        audioButton?.image = RecordSettings.audio.image()
        audioButton?.toolTip = RecordSettings.audio.hint + " — klik untuk ganti"
        window?.makeFirstResponder(overlay)
    }

    @objc private func cycleQuality() {
        let all = RecordQuality.allCases
        RecordSettings.quality = all[(RecordSettings.quality.rawValue + 1) % all.count]
        qualityButton?.title = RecordSettings.quality.label
        qualityButton?.toolTip = RecordSettings.quality.hint + " — klik untuk ganti"
        window?.makeFirstResponder(overlay)
    }

    @objc private func cycleFPS() {
        RecordSettings.fps = RecordSettings.fps == 30 ? 60 : 30
        fpsButton?.title = "\(RecordSettings.fps)fps"
        window?.makeFirstResponder(overlay)
    }

    @objc func toggleCamera() {
        RecordSettings.camera.toggle()
        updateCameraButton()
        overlay?.refreshCamera()
        window?.makeFirstResponder(overlay)
    }

    private func updateCameraButton() {
        let on = RecordSettings.camera
        let image = NSImage(systemSymbolName: on ? "video.fill" : "video.slash", accessibilityDescription: "Kamera")?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        cameraButton?.image = image
        cameraButton?.contentTintColor = on ? NSColor.systemPurple.blended(withFraction: 0.35, of: .white) : NSColor(white: 0.92, alpha: 1)
        cameraButton?.layer?.backgroundColor = on ? NSColor.systemPurple.withAlphaComponent(0.28).cgColor : nil
        cameraButton?.toolTip = on
            ? "Kamera nyala: gelembung muka ikut terekam (seret untuk pindah, klik untuk ganti ukuran). Klik atau C untuk matikan"
            : "Kamera mati. Klik atau C untuk tampilkan gelembung muka seperti Loom"
    }

    @objc private func startRecording() { overlay?.startRecording() }

    func refresh() {
        guard let overlay, overlay.mode == .shot else { return }
        for (tool, button) in toolButtons {
            let active = tool == overlay.tool
            button.contentTintColor = active ? .systemBlue : NSColor(white: 0.92, alpha: 1)
            button.layer?.backgroundColor = active ? NSColor(white: 1, alpha: 0.14).cgColor : nil
        }
        for s in swatches { s.selected = s.color == overlay.color }
        widthLabel.stringValue = "\(Int(overlay.lineWidth))px"
        let style = overlay.sensorStyle
        styleButton?.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: style.label)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        styleButton?.toolTip = "Gaya sensor: \(style.label) — klik untuk pilih (Blur, Mozaik halus, Kotak solid)"
        styleButton?.contentTintColor = overlay.tool == .sensor ? .systemBlue : NSColor(white: 0.7, alpha: 1)
    }

    private func iconButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
        let b = NSButton(image: image ?? NSImage(), target: self, action: action)
        b.isBordered = false
        b.toolTip = tip
        b.contentTintColor = NSColor(white: 0.92, alpha: 1)
        b.wantsLayer = true
        b.layer?.cornerRadius = 5
        b.widthAnchor.constraint(equalToConstant: 28).isActive = true
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return b
    }

    private func separator() -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor(white: 1, alpha: 0.18).cgColor
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return v
    }

    @objc private func pickTool(_ sender: NSButton) {
        guard let tool = toolButtons.first(where: { $0.1 === sender })?.0 else { return }
        overlay?.tool = tool
        window?.makeFirstResponder(overlay)
    }

    @objc private func pickSensorStyle(_ sender: NSButton) {
        guard let overlay else { return }
        let menu = NSMenu()
        for style in SensorStyle.allCases {
            let item = NSMenuItem(title: style.label, action: #selector(setSensorStyle(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = style.rawValue
            item.image = NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil)
            item.state = style == overlay.sensorStyle ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
        window?.makeFirstResponder(overlay)
    }

    @objc private func setSensorStyle(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let style = SensorStyle(rawValue: raw) else { return }
        overlay?.sensorStyle = style
        overlay?.tool = .sensor
    }

    @objc private func autoSensor() {
        overlay?.autoSensor()
        window?.makeFirstResponder(overlay)
    }

    @objc private func undo() { overlay?.undo() }
    @objc private func copyShot() { overlay?.finish(.copy) }
    @objc private func saveShot() { overlay?.finish(.save) }
    @objc private func close() { overlay?.controller?.cancel() }
}

final class Swatch: NSView {
    let color: NSColor
    private let onPick: () -> Void
    var selected = false { didSet { needsDisplay = true } }

    init(color: NSColor, onPick: @escaping () -> Void) {
        self.color = color
        self.onPick = onPick
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 28))
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 28).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let r = NSRect(x: bounds.midX - 7, y: bounds.midY - 7, width: 14, height: 14)
        color.setFill()
        NSBezierPath(ovalIn: r).fill()
        NSColor(white: 1, alpha: selected ? 1 : 0.35).setStroke()
        let ring = NSBezierPath(ovalIn: r.insetBy(dx: selected ? -2.5 : -0.5, dy: selected ? -2.5 : -0.5))
        ring.lineWidth = selected ? 2 : 1
        ring.stroke()
    }

    override func mouseDown(with event: NSEvent) { onPick() }
}
