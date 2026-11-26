import AppKit

enum Tool: CaseIterable {
    case select, pen, line, arrow, rect, marker, text, sensor
}

struct Annotation {
    var tool: Tool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var text: String = ""
    var textRect: CGRect = .zero
    var sensorStyle: SensorStyle = .blur
    /// Saran dari Sensor otomatis: sudah menyensor, ditandai garis putus-putus di preview saja.
    var suggested = false

    /// Kotak ternormalisasi dari titik awal & akhir (dipakai Kotak dan Sensor).
    var rect: CGRect {
        guard let first = points.first else { return .zero }
        let last = points.last ?? first
        return CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                      width: abs(last.x - first.x), height: abs(last.y - first.y))
    }

    static func font(forWidth width: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: 14 + width * 2, weight: .semibold)
    }

    /// Menggambar ke NSGraphicsContext yang sedang aktif (layar atau hasil render).
    func draw() {
        guard let first = points.first else { return }
        let last = points.last ?? first
        color.set()

        switch tool {
        case .select, .sensor:
            break   // Sensor digambar oleh SensorRenderer (butuh piksel asli).

        case .pen, .marker:
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: first)
            if points.count == 1 {
                path.line(to: CGPoint(x: first.x + 0.1, y: first.y))
            }
            for p in points.dropFirst() { path.line(to: p) }
            if tool == .marker {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current?.compositingOperation = .multiply
                color.withAlphaComponent(0.45).set()
                path.lineCapStyle = .butt
                path.lineWidth = width * 5
                path.stroke()
                NSGraphicsContext.restoreGraphicsState()
            } else {
                path.lineWidth = width
                path.stroke()
            }

        case .line:
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineWidth = width
            path.move(to: first)
            path.line(to: last)
            path.stroke()

        case .arrow:
            let dx = last.x - first.x, dy = last.y - first.y
            let length = hypot(dx, dy)
            guard length > 1 else { return }
            let angle = atan2(dy, dx)
            let head = max(12, width * 4.5)
            let spread: CGFloat = .pi / 7
            // Batang berhenti sebelum ujung supaya kepala panah tetap runcing.
            let shaftEnd = CGPoint(x: last.x - cos(angle) * head * 0.7, y: last.y - sin(angle) * head * 0.7)
            let shaft = NSBezierPath()
            shaft.lineCapStyle = .round
            shaft.lineWidth = width
            shaft.move(to: first)
            shaft.line(to: shaftEnd)
            shaft.stroke()

            let tip = NSBezierPath()
            tip.move(to: last)
            tip.line(to: CGPoint(x: last.x - cos(angle - spread) * head, y: last.y - sin(angle - spread) * head))
            tip.line(to: CGPoint(x: last.x - cos(angle + spread) * head, y: last.y - sin(angle + spread) * head))
            tip.close()
            tip.fill()

        case .rect:
            let r = CGRect(x: min(first.x, last.x), y: min(first.y, last.y),
                           width: abs(last.x - first.x), height: abs(last.y - first.y))
            let path = NSBezierPath(rect: r)
            path.lineJoinStyle = .miter
            path.lineWidth = width
            path.stroke()

        case .text:
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
            shadow.shadowOffset = NSSize(width: 0, height: -1)
            shadow.shadowBlurRadius = 2
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Annotation.font(forWidth: width),
                .foregroundColor: color,
                .shadow: shadow,
            ]
            (text as NSString).draw(in: textRect, withAttributes: attrs)
        }
    }
}
