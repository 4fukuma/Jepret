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

        let tools: [(Tool, String, String)] = [
            (.select, "cursorarrow", "Pilih / geser area (V)"),
            (.pen, "pencil", "Pena (P)"),
            (.line, "line.diagonal", "Garis (L)"),
            (.arrow, "arrow.up.right", "Panah (A)"),
            (.rect, "rectangle", "Kotak (R)"),
            (.marker, "highlighter", "Stabilo (M)"),
            (.text, "textformat", "Teks (T)"),
        ]
        for (tool, symbol, tip) in tools {
            let b = iconButton(symbol, tip, #selector(pickTool(_:)))
            toolButtons.append((tool, b))
            stack.addArrangedSubview(b)
        }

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

    func refresh() {
        guard let overlay else { return }
        for (tool, button) in toolButtons {
            let active = tool == overlay.tool
            button.contentTintColor = active ? .systemBlue : NSColor(white: 0.92, alpha: 1)
            button.layer?.backgroundColor = active ? NSColor(white: 1, alpha: 0.14).cgColor : nil
        }
        for s in swatches { s.selected = s.color == overlay.color }
        widthLabel.stringValue = "\(Int(overlay.lineWidth))px"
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
