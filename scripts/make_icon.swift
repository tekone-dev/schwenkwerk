// Erzeugt das App-Symbol (Slider) als PNG in 1024 px: swift make_icon.swift <out.png>
import AppKit

let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    // Hintergrund: abgerundetes Quadrat (macOS-Raster, 824 px mit Rand)
    let inset: CGFloat = 100
    let bg = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let bgPath = NSBezierPath(roundedRect: bg, xRadius: 185, yRadius: 185)
    NSGradient(colors: [NSColor(calibratedRed: 0.10, green: 0.18, blue: 0.36, alpha: 1),
                        NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.16, alpha: 1)])!
        .draw(in: bgPath, angle: -90)

    let metal = NSGradient(colors: [NSColor(white: 0.93, alpha: 1), NSColor(white: 0.62, alpha: 1)])!
    // Füße
    NSColor(white: 0.78, alpha: 1).setStroke()
    for x in [270.0, 754.0] {
        let p = NSBezierPath()
        p.lineWidth = 34
        p.lineCapStyle = .round
        p.move(to: NSPoint(x: x, y: 420)); p.line(to: NSPoint(x: x - 70, y: 230))
        p.move(to: NSPoint(x: x, y: 420)); p.line(to: NSPoint(x: x + 70, y: 230))
        p.stroke()
    }
    // Schiene (zwei Teleskop-Schienen)
    metal.draw(in: NSBezierPath(roundedRect: NSRect(x: 190, y: 410, width: 644, height: 56), xRadius: 28, yRadius: 28), angle: -90)
    NSColor(calibratedRed: 0.20, green: 0.55, blue: 1.0, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 230, y: 470, width: 564, height: 26), xRadius: 13, yRadius: 13).fill()
    // Schlitten
    metal.draw(in: NSBezierPath(roundedRect: NSRect(x: 420, y: 496, width: 184, height: 60), xRadius: 16, yRadius: 16), angle: -90)
    // Kamera
    NSColor(white: 0.12, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 400, y: 560, width: 224, height: 150), xRadius: 26, yRadius: 26).fill()
    NSBezierPath(roundedRect: NSRect(x: 455, y: 706, width: 70, height: 26), xRadius: 8, yRadius: 8).fill()
    // Objektiv
    NSColor(white: 0.12, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 612, y: 585, width: 90, height: 100), xRadius: 14, yRadius: 14).fill()
    NSColor(calibratedRed: 0.20, green: 0.55, blue: 1.0, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 466, y: 590, width: 90, height: 90)).fill()
    NSColor(white: 0.05, alpha: 1).setFill()
    NSBezierPath(ovalIn: NSRect(x: 488, y: 612, width: 46, height: 46)).fill()
    return true
}
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
img.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
