// Draws Perch's app icon: a dark rounded square with a glowing notch and three app dots.
import AppKit

func draw(_ px: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = px / 1024
    let body = NSRect(x: 100 * s, y: 100 * s, width: 824 * s, height: 824 * s)
    let bg = NSBezierPath(roundedRect: body, xRadius: 185 * s, yRadius: 185 * s)
    NSGradient(colors: [NSColor(red: 0.16, green: 0.13, blue: 0.3, alpha: 1),
                        NSColor(red: 0.04, green: 0.04, blue: 0.07, alpha: 1)])!.draw(in: bg, angle: -90)
    // Glow under the notch
    let glow = NSBezierPath(ovalIn: NSRect(x: 250 * s, y: 430 * s, width: 524 * s, height: 360 * s))
    NSGradient(colors: [NSColor(red: 0.62, green: 0.45, blue: 1, alpha: 0.55), .clear])!
        .draw(in: glow, relativeCenterPosition: .zero)
    // Notch
    let notch = NSBezierPath(roundedRect: NSRect(x: 292 * s, y: 600 * s, width: 440 * s, height: 220 * s),
                             xRadius: 90 * s, yRadius: 90 * s)
    NSColor.black.setFill(); notch.fill()
    NSColor.black.setFill(); NSBezierPath(rect: NSRect(x: 292 * s, y: 730 * s, width: 440 * s, height: 194 * s)).fill()
    // Three app dots inside the notch
    let colors = [NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1),
                  NSColor(red: 0.1, green: 0.75, blue: 0.55, alpha: 1),
                  NSColor(red: 0.45, green: 0.55, blue: 1, alpha: 1)]
    for (i, c) in colors.enumerated() {
        c.setFill()
        NSBezierPath(roundedRect: NSRect(x: (362 + CGFloat(i) * 110) * s, y: 650 * s, width: 80 * s, height: 80 * s),
                     xRadius: 22 * s, yRadius: 22 * s).fill()
    }
    // Panel dropping from the notch
    let panel = NSBezierPath(roundedRect: NSRect(x: 232 * s, y: 230 * s, width: 560 * s, height: 320 * s),
                             xRadius: 60 * s, yRadius: 60 * s)
    NSColor(white: 1, alpha: 0.1).setFill(); panel.fill()
    NSColor(white: 1, alpha: 0.18).setStroke(); panel.lineWidth = 4 * s; panel.stroke()
    for (i, w) in [380.0, 300.0, 340.0].enumerated() {
        NSColor(white: 1, alpha: 0.35).setFill()
        NSBezierPath(roundedRect: NSRect(x: 292 * s, y: (460 - CGFloat(i) * 70) * s, width: CGFloat(w) * s, height: 30 * s),
                     xRadius: 15 * s, yRadius: 15 * s).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(CGFloat(px)).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
