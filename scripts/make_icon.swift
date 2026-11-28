// Draws the FileOps icon (original artwork) and writes an .iconset folder.
// usage: swift scripts/make_icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext

    // Squircle-ish rounded square with a little margin, as macOS icons have.
    let inset = s * 0.09
    let body = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = CGPath(roundedRect: body, cornerWidth: body.width * 0.225, cornerHeight: body.width * 0.225, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(path); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(path); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                          colors: [NSColor(calibratedRed: 0.10, green: 0.62, blue: 0.62, alpha: 1).cgColor,
                                   NSColor(calibratedRed: 0.18, green: 0.24, blue: 0.62, alpha: 1).cgColor] as CFArray,
                          locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])

    // Six-segment ring (the wheel) with one highlighted segment.
    let c = CGPoint(x: s / 2, y: s / 2)
    let rOut = body.width * 0.34, rIn = body.width * 0.17
    for i in 0..<6 {
        let gap = 0.07
        let a0 = Double(i) / 6 * 2 * .pi + gap + .pi / 2, a1 = Double(i + 1) / 6 * 2 * .pi - gap + .pi / 2
        let seg = CGMutablePath()
        seg.addArc(center: c, radius: rOut, startAngle: a0, endAngle: a1, clockwise: false)
        seg.addArc(center: c, radius: rIn, startAngle: a1, endAngle: a0, clockwise: true)
        seg.closeSubpath()
        ctx.addPath(seg)
        let hot = i == 0
        ctx.setFillColor((hot ? NSColor(calibratedRed: 1.0, green: 0.78, blue: 0.30, alpha: 1)
                              : NSColor.white.withAlphaComponent(0.88)).cgColor)
        ctx.fillPath()
    }
    // Centre dot.
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillEllipse(in: CGRect(x: c.x - rIn * 0.45, y: c.y - rIn * 0.45, width: rIn * 0.9, height: rIn * 0.9))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! draw(px).write(to: out.appendingPathComponent("icon_\(name).png"))
}
print("wrote \(out.path)")
