// Gambar ikon app (gradasi + simbol kamera) ke folder .iconset.
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for mult in [1, 2] {
        let px = base * mult
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let s = CGFloat(px), inset = s * 0.09
        let r = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        NSGradient(starting: NSColor(red: 0.55, green: 0.36, blue: 0.98, alpha: 1),
                   ending: NSColor(red: 0.18, green: 0.45, blue: 0.96, alpha: 1))!
            .draw(in: NSBezierPath(roundedRect: r, xRadius: r.width * 0.22, yRadius: r.width * 0.22), angle: -60)
        let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .semibold)
            .applying(.init(paletteColors: [.white]))
        if let sym = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
            sym.draw(in: NSRect(x: (s - sym.size.width) / 2, y: (s - sym.size.height) / 2,
                                width: sym.size.width, height: sym.size.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = mult == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name)"))
    }
}
