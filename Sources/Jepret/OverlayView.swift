import AppKit

/// Layar beku satu monitor: pilih area, coret, lalu salin/simpan.
final class OverlayView: NSView, NSTextFieldDelegate {
    let image: CGImage
    let scale: CGFloat
    let mode: CaptureMode
    private let screenImage: NSImage
    weak var controller: CaptureController?

    var selection: NSRect?
    var annotations: [Annotation] = []
    private var current: Annotation?

    var tool: Tool = .select { didSet { toolbar.refresh(); needsDisplay = true } }
    var color: NSColor = .systemRed {
        didSet {
            if let i = selectedSensor, annotations[i].sensorStyle == .solid {
                pushHistory()
                annotations[i].color = color
                needsDisplay = true
            }
            toolbar.refresh()
        }
    }
    var sensorStyle: SensorStyle = SensorStyle.saved {
        didSet {
            SensorStyle.saved = sensorStyle
            if let i = selectedSensor, annotations[i].sensorStyle != sensorStyle {
                pushHistory()
                annotations[i].sensorStyle = sensorStyle
            }
            toolbar.refresh()
            needsDisplay = true
        }
    }
    /// Sensor yang sedang dipilih (bisa digeser, diubah ukuran, dihapus).
    var selectedSensor: Int? { didSet { needsDisplay = true } }
    private var history: [[Annotation]] = []
    private var dragSnapshot: [Annotation]?
    private var flash: String?
    private(set) lazy var sensorRenderer = SensorRenderer(image: image, scale: scale)
    var lineWidth: CGFloat = 3 { didSet { toolbar.refresh() } }

    private enum Drag {
        case none
        case creating(start: NSPoint)
        case moving(start: NSPoint, original: NSRect)
        case resizing(handle: Int, original: NSRect)
        case drawing
        case sensorMoving(index: Int, start: NSPoint, original: NSRect)
        case sensorResizing(index: Int, handle: Int, original: NSRect)
    }
    private var drag: Drag = .none

    private lazy var toolbar = Toolbar(overlay: self)
    private var textField: NSTextField?

    init(frame: NSRect, image: CGImage, scale: CGFloat, mode: CaptureMode = .shot) {
        self.image = image
        self.scale = scale
        self.mode = mode
        self.screenImage = NSImage(cgImage: image, size: frame.size)
        super.init(frame: frame)
        addSubview(toolbar)
        toolbar.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    // MARK: - Gambar

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .high
        screenImage.draw(in: bounds)

        let dim = NSBezierPath(rect: bounds)
        if let sel = selection {
            dim.appendRect(sel)
            dim.windingRule = .evenOdd
        }
        NSColor.black.withAlphaComponent(0.45).setFill()
        dim.fill()

        guard let sel = selection else {
            let hint = mode == .record
                ? "Seret untuk memilih area yang direkam  ·  Esc untuk batal"
                : "Seret untuk memilih area  ·  Esc untuk batal"
            drawHint(hint, at: NSPoint(x: bounds.midX, y: bounds.midY))
            return
        }

        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: sel).addClip()
        annotations.forEach(drawAnnotation)
        current.map(drawAnnotation)
        NSGraphicsContext.restoreGraphicsState()
        drawSensorMarks()

        let border = NSBezierPath(rect: sel.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        border.setLineDash([4, 3], count: 2, phase: 0)
        (mode == .record ? NSColor.systemRed : NSColor.white).setStroke()
        border.stroke()

        for h in handleRects(for: sel) {
            NSColor.white.setFill()
            NSBezierPath(rect: h).fill()
            NSColor.black.withAlphaComponent(0.6).setStroke()
            NSBezierPath(rect: h).stroke()
        }

        let label = "\(Int(sel.width * scale)) × \(Int(sel.height * scale))"
        var labelPoint = NSPoint(x: sel.minX, y: sel.maxY + 6)
        if labelPoint.y > bounds.maxY - 22 { labelPoint.y = sel.maxY - 24 }
        drawBadge(label, at: labelPoint)

        if let flash {
            drawHint(flash, at: NSPoint(x: sel.midX, y: min(sel.maxY - 24, bounds.maxY - 40)))
        }
    }

    private func drawAnnotation(_ a: Annotation) {
        if a.tool == .sensor { sensorRenderer.draw(a) } else { a.draw() }
    }

    /// Garis putus-putus untuk saran Sensor otomatis + pegangan sensor terpilih. Hanya di layar.
    private func drawSensorMarks() {
        for (i, a) in annotations.enumerated() where a.tool == .sensor && (a.suggested || i == selectedSensor) {
            let path = NSBezierPath(roundedRect: a.rect.insetBy(dx: -1.5, dy: -1.5), xRadius: 4, yRadius: 4)
            path.lineWidth = 1.5
            if a.suggested && i != selectedSensor {
                path.setLineDash([5, 3], count: 2, phase: 0)
                NSColor.systemOrange.setStroke()
            } else {
                NSColor.systemBlue.setStroke()
            }
            path.stroke()
        }
        if let i = selectedSensor, i < annotations.count {
            for h in handleRects(for: annotations[i].rect, size: 6) {
                NSColor.white.setFill()
                NSBezierPath(ovalIn: h).fill()
                NSColor.systemBlue.setStroke()
                NSBezierPath(ovalIn: h).stroke()
            }
        }
    }

    private func sensorIndex(at p: NSPoint) -> Int? {
        annotations.indices.reversed().first { annotations[$0].tool == .sensor && annotations[$0].rect.contains(p) }
    }

    func pushHistory() {
        history.append(annotations)
        if history.count > 100 { history.removeFirst() }
    }

    private func showFlash(_ text: String) {
        flash = text
        needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard self?.flash == text else { return }
            self?.flash = nil
            self?.needsDisplay = true
        }
    }

    private func drawHint(_ text: String, at center: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let box = NSRect(x: center.x - size.width / 2 - 14, y: center.y - size.height / 2 - 8,
                         width: size.width + 28, height: size.height + 16)
        NSColor.black.withAlphaComponent(0.6).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        (text as NSString).draw(at: NSPoint(x: box.minX + 14, y: box.minY + 8), withAttributes: attrs)
    }

    private func drawBadge(_ text: String, at origin: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let box = NSRect(x: origin.x, y: origin.y, width: size.width + 12, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: NSPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attrs)
    }

    private func handleRects(for r: NSRect, size s: CGFloat = 7) -> [NSRect] {
        let pts = [
            NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.midX, y: r.minY), NSPoint(x: r.maxX, y: r.minY),
            NSPoint(x: r.maxX, y: r.midY),
            NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.midX, y: r.maxY), NSPoint(x: r.minX, y: r.maxY),
            NSPoint(x: r.minX, y: r.midY),
        ]
        return pts.map { NSRect(x: $0.x - s / 2, y: $0.y - s / 2, width: s, height: s) }
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        commitText()
        let p = convert(event.locationInWindow, from: nil)

        if let sel = selection, mode == .shot {
            // Pegangan sensor terpilih didahulukan dari pegangan area.
            if let i = selectedSensor, i < annotations.count,
               let h = handleRects(for: annotations[i].rect, size: 6).firstIndex(where: { $0.insetBy(dx: -4, dy: -4).contains(p) }) {
                dragSnapshot = annotations
                drag = .sensorResizing(index: i, handle: h, original: annotations[i].rect)
                return
            }
            if sel.contains(p), tool == .select || tool == .sensor, let i = sensorIndex(at: p) {
                selectedSensor = i
                dragSnapshot = annotations
                drag = .sensorMoving(index: i, start: p, original: annotations[i].rect)
                return
            }
            selectedSensor = nil
        }

        if let sel = selection {
            if let h = handleRects(for: sel).firstIndex(where: { $0.insetBy(dx: -5, dy: -5).contains(p) }) {
                drag = .resizing(handle: h, original: sel)
                return
            }
            if sel.contains(p) {
                if mode == .record {
                    drag = .moving(start: p, original: sel)
                    return
                }
                switch tool {
                case .select:
                    drag = .moving(start: p, original: sel)
                case .text:
                    beginText(at: p)
                default:
                    current = Annotation(tool: tool, points: [p], color: color, width: lineWidth, sensorStyle: sensorStyle)
                    drag = .drawing
                }
                return
            }
        }

        // Klik di luar area: mulai pilih area baru.
        selection = nil
        annotations.removeAll()
        history.removeAll()
        selectedSensor = nil
        toolbar.isHidden = true
        drag = .creating(start: p)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = clamp(convert(event.locationInWindow, from: nil))
        switch drag {
        case .none:
            return
        case .creating(let start):
            selection = rounded(NSRect(x: min(start.x, p.x), y: min(start.y, p.y),
                                       width: abs(p.x - start.x), height: abs(p.y - start.y)))
        case .moving(let start, let original):
            var r = original.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
            r.origin.x = min(max(r.origin.x, bounds.minX), bounds.maxX - r.width)
            r.origin.y = min(max(r.origin.y, bounds.minY), bounds.maxY - r.height)
            selection = rounded(r)
        case .resizing(let handle, let original):
            selection = rounded(resize(original, handle: handle, to: p))
        case .drawing:
            guard var a = current else { return }
            if a.tool == .pen || a.tool == .marker {
                a.points.append(p)
            } else {
                a.points = [a.points[0], p]
            }
            current = a
        case .sensorMoving(let i, let start, let original):
            guard let sel = selection else { return }
            var r = original.offsetBy(dx: (p.x - start.x).rounded(), dy: (p.y - start.y).rounded())
            r.origin.x = min(max(r.origin.x, sel.minX - r.width + 4), sel.maxX - 4)
            r.origin.y = min(max(r.origin.y, sel.minY - r.height + 4), sel.maxY - 4)
            setSensorRect(i, r)
        case .sensorResizing(let i, let handle, let original):
            let r = rounded(resize(original, handle: handle, to: p))
            if r.width >= 4, r.height >= 4 { setSensorRect(i, r) }
        }
        layoutToolbar()
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        switch drag {
        case .creating:
            if let sel = selection, sel.width < 4 || sel.height < 4 {
                selection = nil
            }
        case .drawing:
            if var a = current {
                if a.tool == .sensor {
                    a.points = [a.points[0], a.points.last ?? a.points[0]].map { CGPoint(x: $0.x.rounded(), y: $0.y.rounded()) }
                    if a.rect.width >= 4, a.rect.height >= 4 {
                        pushHistory()
                        annotations.append(a)
                        selectedSensor = annotations.count - 1
                    }
                } else {
                    pushHistory()
                    annotations.append(a)
                }
            }
            current = nil
        case .sensorMoving, .sensorResizing:
            if let snap = dragSnapshot, sensorChanged { history.append(snap) }
            dragSnapshot = nil
            sensorChanged = false
        default:
            break
        }
        drag = .none
        layoutToolbar()
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.5 else { return }
        lineWidth = min(30, max(1, lineWidth + (delta > 0 ? 1 : -1)))
    }

    private var sensorChanged = false

    private func setSensorRect(_ i: Int, _ r: NSRect) {
        guard i < annotations.count else { return }
        annotations[i].points = [r.origin, CGPoint(x: r.maxX, y: r.maxY)]
        annotations[i].suggested = false
        sensorChanged = true
    }

    private func clamp(_ p: NSPoint) -> NSPoint {
        NSPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
    }

    /// Bulatkan ke titik utuh supaya potongan piksel tidak kabur.
    private func rounded(_ r: NSRect) -> NSRect {
        NSRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
    }

    private func resize(_ r: NSRect, handle: Int, to p: NSPoint) -> NSRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        switch handle {
        case 0: minX = p.x; minY = p.y
        case 1: minY = p.y
        case 2: maxX = p.x; minY = p.y
        case 3: maxX = p.x
        case 4: maxX = p.x; maxY = p.y
        case 5: maxY = p.y
        case 6: minX = p.x; maxY = p.y
        case 7: minX = p.x
        default: break
        }
        return NSRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
    }

    // MARK: - Teks

    private func beginText(at p: NSPoint) {
        let font = Annotation.font(forWidth: lineWidth)
        let height = ceil(font.ascender - font.descender + font.leading) + 4
        let field = NSTextField(frame: NSRect(x: p.x, y: p.y - height / 2, width: 60, height: height))
        field.font = font
        field.textColor = color
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.isEditable = true
        field.usesSingleLineMode = true
        field.delegate = self
        field.target = self
        field.action = #selector(textEntered(_:))
        addSubview(field)
        window?.makeFirstResponder(field)
        textField = field
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = textField else { return }
        let w = (field.stringValue as NSString).size(withAttributes: [.font: field.font as Any]).width
        field.setFrameSize(NSSize(width: max(60, w + 16), height: field.frame.height))
    }

    @objc private func textEntered(_ sender: NSTextField) {
        commitText()
    }

    private func commitText() {
        guard let field = textField else { return }
        textField = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty {
            var a = Annotation(tool: .text, points: [field.frame.origin], color: color, width: lineWidth)
            a.text = text
            // draw(in:) rata atas; sel teks AppKit punya inset ±2 pt di kiri.
            // Kotak diperlebar ke kanan & bawah saja supaya posisi atasnya tetap.
            let f = field.frame
            a.textRect = NSRect(x: f.minX + 2, y: f.minY - 20, width: f.width + 200, height: f.height + 20)
            pushHistory()
            annotations.append(a)
        }
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func cancelText() {
        textField?.removeFromSuperview()
        textField = nil
        window?.makeFirstResponder(self)
    }

    // MARK: - Keyboard

    override func cancelOperation(_ sender: Any?) {
        if textField != nil { cancelText() } else { controller?.cancel() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard mode == .shot, textField == nil, event.modifierFlags.contains(.command) else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "c": finish(.copy); return true
        case "s": finish(.save); return true
        case "z": undo(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil); return }               // Esc
        if event.keyCode == 36 || event.keyCode == 76 {                         // Enter
            if mode == .record { startRecording() } else { finish(.copy) }
            return
        }
        if mode == .record, event.charactersIgnoringModifiers?.lowercased() == "c" {   // C = kamera
            toolbar.toggleCamera()
            return
        }
        guard mode == .shot else { super.keyDown(with: event); return }
        if event.keyCode == 51 || event.keyCode == 117 {                        // Delete / ⌦
            deleteSelectedSensor()
            return
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v": tool = .select
        case "p": tool = .pen
        case "l": tool = .line
        case "a": tool = .arrow
        case "r": tool = .rect
        case "m": tool = .marker
        case "t": tool = .text
        case "s":
            // S pertama: alat Sensor. S lagi: ganti gaya (Blur → Mozaik → Kotak).
            if tool == .sensor {
                sensorStyle = sensorStyle.next
                showFlash("Sensor: \(sensorStyle.label)")
            } else {
                tool = .sensor
                showFlash("Sensor: \(sensorStyle.label)  ·  S lagi untuk ganti gaya")
            }
        default: super.keyDown(with: event)
        }
    }

    // MARK: - Aksi

    func undo() {
        guard let previous = history.popLast() else { return }
        annotations = previous
        selectedSensor = nil
        needsDisplay = true
    }

    func deleteSelectedSensor() {
        guard let i = selectedSensor, i < annotations.count else { return }
        pushHistory()
        annotations.remove(at: i)
        selectedSensor = nil
    }

    /// Potongan piksel asli area pilihan (tanpa anotasi).
    private func croppedOriginal() -> CGImage? {
        guard let sel = selection else { return nil }
        let crop = CGRect(x: sel.minX * scale, y: (bounds.height - sel.maxY) * scale,
                          width: sel.width * scale, height: sel.height * scale).integral
        return image.cropping(to: crop)
    }

    /// Sensor otomatis: OCR area pilihan, tandai email / nomor telepon / angka ≥8 digit.
    func autoSensor() {
        guard let sel = selection, let piece = croppedOriginal() else { return }
        showFlash("Mencari data sensitif…")
        let style = sensorStyle, color = self.color, width = lineWidth
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let boxes = SensitiveText.detect(in: piece)
            DispatchQueue.main.async {
                guard let self, self.selection == sel else { return }
                let existing = self.annotations.filter { $0.tool == .sensor }.map(\.rect)
                let found: [Annotation] = boxes.compactMap { b in
                    let r = NSRect(x: sel.minX + b.minX * sel.width, y: sel.minY + b.minY * sel.height,
                                   width: b.width * sel.width, height: b.height * sel.height)
                        .insetBy(dx: -3, dy: -2).integral.intersection(sel)
                    guard r.width >= 4, r.height >= 4,
                          !existing.contains(where: { $0.intersection(r).width * $0.intersection(r).height > r.width * r.height * 0.6 })
                    else { return nil }
                    var a = Annotation(tool: .sensor, points: [r.origin, CGPoint(x: r.maxX, y: r.maxY)],
                                       color: color, width: width, sensorStyle: style)
                    a.suggested = true
                    return a
                }
                if found.isEmpty {
                    self.showFlash("Tidak ada email / nomor / ID yang terdeteksi")
                    return
                }
                self.pushHistory()
                self.annotations.append(contentsOf: found)
                self.selectedSensor = nil
                self.tool = .sensor
                self.showFlash("\(found.count) saran sensor · klik lalu Delete untuk buang")
            }
        }
    }

    func startRecording() {
        guard let sel = selection else { return }
        controller?.beginRecording(from: self, rect: sel)
    }

    func finish(_ action: CaptureController.Action) {
        commitText()
        guard let sel = selection, let output = renderSelection() else { return }
        controller?.finish(output, pointSize: sel.size, action: action)
    }

    /// Potong piksel asli lalu gambar anotasi di atasnya pada resolusi penuh.
    func renderSelection() -> CGImage? {
        guard let sel = selection, sel.width >= 1, sel.height >= 1 else { return nil }
        let pxW = Int((sel.width * scale).rounded()), pxH = Int((sel.height * scale).rounded())
        let space = image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: pxW, height: pxH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        let crop = CGRect(x: sel.minX * scale, y: (bounds.height - sel.maxY) * scale,
                          width: CGFloat(pxW), height: CGFloat(pxH)).integral
        if let piece = image.cropping(to: crop) {
            ctx.draw(piece, in: CGRect(x: 0, y: 0, width: pxW, height: pxH))
        }

        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -sel.minX, y: -sel.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        annotations.forEach(drawAnnotation)
        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    // MARK: - Toolbar

    /// Beri tahu controller area rekam terbaru (untuk gelembung kamera).
    func refreshCamera() {
        guard mode == .record else { return }
        guard let sel = selection, let w = window, sel.width >= 1 else {
            if !RecordSettings.camera { FaceCam.shared.hide() }
            return
        }
        controller?.recordAreaChanged(sel.offsetBy(dx: w.frame.minX, dy: w.frame.minY))
    }

    private func layoutToolbar() {
        refreshCamera()
        guard let sel = selection, case .none = drag else {
            if case .drawing = drag { return }
            toolbar.isHidden = selection == nil || isCreating
            return
        }
        let size = toolbar.fittingSize
        var x = sel.maxX - size.width
        x = min(max(x, bounds.minX + 6), bounds.maxX - size.width - 6)
        var y = sel.minY - size.height - 8
        if y < bounds.minY + 6 { y = sel.maxY + 8 }
        if y + size.height > bounds.maxY - 6 { y = sel.minY + 8 }
        toolbar.frame = NSRect(x: x, y: y, width: size.width, height: size.height)
        toolbar.isHidden = false
    }

    private var isCreating: Bool {
        if case .creating = drag { return true }
        return false
    }
}
