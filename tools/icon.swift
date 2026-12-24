// swift tools/icon.swift   regenerates assets/Isle.icns and extension/icons/*.png
import AppKit

func color(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// Drawn on a 1024 canvas: a dusk squircle with the island dropping from the top and lit level bars inside.
func png(_ px: Int, margin: CGFloat) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let t = NSAffineTransform()
    t.scale(by: CGFloat(px) / 1024)
    t.concat()

    let tile = NSRect(x: margin, y: margin, width: 1024 - margin * 2, height: 1024 - margin * 2)
    let squircle = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    squircle.addClip()
    NSGradient(colors: [color(0xff8a5c), color(0xc2457e), color(0x3b2a8c)])!.draw(in: tile, angle: -70)

    let w = tile.width * 0.72, h = tile.height * 0.44
    let island = NSRect(x: tile.midX - w / 2, y: tile.maxY - h, width: w, height: h + 200)
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.45)
    shadow.shadowBlurRadius = 40 * CGFloat(px) / 1024
    shadow.shadowOffset = NSSize(width: 0, height: -18 * CGFloat(px) / 1024)
    NSGraphicsContext.saveGraphicsState()
    shadow.set()
    color(0x050507).setFill()
    NSBezierPath(roundedRect: island, xRadius: h * 0.42, yRadius: h * 0.42).fill()
    NSGraphicsContext.restoreGraphicsState()

    let bar = w * 0.085, gap = w * 0.06
    for (i, factor) in [0.30, 0.56, 0.42, 0.22].enumerated() {
        let x = tile.midX - (bar * 4 + gap * 3) / 2 + CGFloat(i) * (bar + gap)
        let height = h * factor
        NSGradient(colors: [color(0xc9b8ff), color(0xffffff)])!.draw(
            in: NSBezierPath(roundedRect: NSRect(x: x, y: island.minY + h * 0.2, width: bar, height: height), xRadius: bar / 2, yRadius: bar / 2), angle: 90)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let set = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Isle.iconset")
try? FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(size, margin: 100).write(to: set.appendingPathComponent("icon_\(size)x\(size).png"))
    try png(size * 2, margin: 100).write(to: set.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "assets/Isle.icns"]
try p.run()
p.waitUntilExit()
for size in [16, 32, 48, 128] {
    try png(size, margin: 32).write(to: URL(fileURLWithPath: "extension/icons/\(size).png"))
}
