// Draws Recast's app icon and writes App/Assets.xcassets/AppIcon.appiconset.
// Run from the repo root: swift scripts/make-icon.swift
import AppKit

let canvas: CGFloat = 1024
func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat(hex >> 16 & 0xff) / 255, green: CGFloat(hex >> 8 & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: a)
}

func card(_ ctx: CGContext, center: CGPoint, angle: CGFloat, fill: CGColor, fold: CGColor) {
    let w: CGFloat = 330, h: CGFloat = 420, r: CGFloat = 36, f: CGFloat = 96
    ctx.saveGState()
    ctx.translateBy(x: center.x, y: center.y)
    ctx.rotate(by: angle * .pi / 180)
    let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
    // Sheet with the top-right corner folded.
    let path = CGMutablePath()
    path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
    path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY + r), radius: r)
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - f))
    path.addLine(to: CGPoint(x: rect.maxX - f, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY - r), radius: r)
    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
    path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + r, y: rect.minY), radius: r)
    path.closeSubpath()
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: color(0x041418, 0.45))
    ctx.addPath(path); ctx.setFillColor(fill); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    let foldPath = CGMutablePath()
    foldPath.move(to: CGPoint(x: rect.maxX, y: rect.maxY - f))
    foldPath.addLine(to: CGPoint(x: rect.maxX - f + 14, y: rect.maxY - f + 14))
    foldPath.addLine(to: CGPoint(x: rect.maxX - f, y: rect.maxY))
    foldPath.closeSubpath()
    ctx.addPath(foldPath); ctx.setFillColor(fold); ctx.fillPath()
    ctx.restoreGState()
}

let image = NSImage(size: NSSize(width: canvas, height: canvas), flipped: false) { _ in
    guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
    // macOS icon grid: an 824 pt body centred on the 1024 canvas.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 186, cornerHeight: 186, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: color(0x000000, 0.28))
    ctx.addPath(squircle); ctx.setFillColor(color(0x123B47)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [color(0x1D5A69), color(0x0B2830)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // The original (cream) and what it becomes (amber), with an arc carrying one into the other.
    card(ctx, center: CGPoint(x: 420, y: 500), angle: 9, fill: color(0xF1EBDD), fold: color(0xCFC6B3))
    card(ctx, center: CGPoint(x: 610, y: 470), angle: -7, fill: color(0xF29A3A), fold: color(0xC9731F))

    ctx.setStrokeColor(color(0xFFFFFF, 0.95))
    ctx.setLineWidth(34); ctx.setLineCap(.round)
    let arc = CGMutablePath()
    arc.addArc(center: CGPoint(x: 520, y: 560), radius: 250, startAngle: 152 * .pi / 180, endAngle: 58 * .pi / 180, clockwise: true)
    ctx.addPath(arc); ctx.strokePath()
    // Arrowhead at the arc's end, pointing along the direction of travel.
    let endAngle: CGFloat = 58 * .pi / 180
    let end = CGPoint(x: 520 + 250 * cos(endAngle), y: 560 + 250 * sin(endAngle))
    let heading: CGFloat = endAngle - .pi / 2
    let head = CGMutablePath()
    let tip = CGPoint(x: end.x + 46 * cos(heading), y: end.y + 46 * sin(heading))
    head.move(to: tip)
    head.addLine(to: CGPoint(x: end.x + 58 * cos(heading + 2.3), y: end.y + 58 * sin(heading + 2.3)))
    head.addLine(to: CGPoint(x: end.x + 58 * cos(heading - 2.3), y: end.y + 58 * sin(heading - 2.3)))
    head.closeSubpath()
    ctx.setFillColor(color(0xFFFFFF, 0.95)); ctx.addPath(head); ctx.fillPath()
    ctx.restoreGState()
    return true
}

let set = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
var entries: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let px = pt * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try rep.representation(using: .png, properties: [:])!.write(to: set.appendingPathComponent(name))
        entries.append("""
            { "idiom" : "mac", "size" : "\(pt)x\(pt)", "scale" : "\(scale)x", "filename" : "\(name)" }
        """)
    }
}
try """
{
  "images" : [
\(entries.joined(separator: ",\n"))
  ],
  "info" : { "version" : 1, "author" : "xcode" }
}
""".write(to: set.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
try #"{ "info" : { "version" : 1, "author" : "xcode" } }"#.write(
    to: set.deletingLastPathComponent().appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("wrote \(set.path)")
