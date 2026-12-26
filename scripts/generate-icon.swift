import AppKit

// Draws the Optician app icon: a pair of glasses whose lenses are screens, the left one still out of focus.
// Usage: swift scripts/generate-icon.swift Crisp/Assets.xcassets/AppIcon.appiconset

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(calibratedRed: red, green: green, blue: blue, alpha: alpha)
}

func renderMaster() -> NSImage {
    let size: CGFloat = 1024
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()
    guard let context = NSGraphicsContext.current?.cgContext else { fatalError("no context") }

    let plate = NSBezierPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 24, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    color(0.02, 0.30, 0.36).setFill()
    plate.fill()
    context.restoreGState()
    NSGradient(colors: [color(0.09, 0.62, 0.62), color(0.02, 0.27, 0.38)])!.draw(in: plate, angle: -90)

    let width: CGFloat = 290, height: CGFloat = 214, gap: CGFloat = 74
    let y = (size - height) / 2
    let left = CGRect(x: size / 2 - gap / 2 - width, y: y, width: width, height: height)
    let right = CGRect(x: size / 2 + gap / 2, y: y, width: width, height: height)

    // Out of focus: a few large tiles.
    context.saveGState()
    NSBezierPath(roundedRect: left, xRadius: 52, yRadius: 52).addClip()
    let shades: [CGFloat] = [0.30, 0.55, 0.40, 0.62, 0.36, 0.50]
    for row in 0..<2 {
        for column in 0..<3 {
            NSColor.white.withAlphaComponent(shades[(row * 3 + column) % shades.count]).setFill()
            NSBezierPath(rect: CGRect(x: left.minX + CGFloat(column) * width / 3, y: left.minY + CGFloat(row) * height / 2,
                                      width: width / 3 + 1, height: height / 2 + 1)).fill()
        }
    }
    context.restoreGState()
    // In focus.
    NSGradient(colors: [.white, color(0.80, 0.95, 0.95)])!
        .draw(in: NSBezierPath(roundedRect: right, xRadius: 52, yRadius: 52), angle: -90)

    NSColor.white.setStroke()
    for lens in [left, right] {
        let rim = NSBezierPath(roundedRect: lens, xRadius: 52, yRadius: 52)
        rim.lineWidth = 34
        rim.stroke()
    }
    let bridge = NSBezierPath()
    bridge.move(to: CGPoint(x: left.maxX + 6, y: left.midY + 22))
    bridge.curve(to: CGPoint(x: right.minX - 6, y: right.midY + 22),
                 controlPoint1: CGPoint(x: left.maxX + 24, y: left.midY + 62),
                 controlPoint2: CGPoint(x: right.minX - 24, y: right.midY + 62))
    bridge.lineWidth = 34
    bridge.lineCapStyle = .round
    bridge.stroke()

    image.unlockFocus()
    return image
}

func writePNG(_ image: NSImage, pixels: Int, to path: String) {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let master = renderMaster()
for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    writePNG(master, pixels: pixels, to: "\(outDir)/icon_\(pixels).png")
}
