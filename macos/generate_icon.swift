// Draws the TinyDictate icon and packs it with iconutil.
// Usage: generate_icon <output.icns>
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: generate_icon <output.icns>\n".utf8))
    exit(64)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255,
                                            CGFloat(hex & 255) / 255, alpha])!
}

/// Apple's continuous-corner curve: superelliptic shoulders instead of circular arcs.
func squircle(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    let a = radius * 1.52866, b = radius * 1.08849, c = radius * 0.86841, d = radius * 0.63149
    let e = radius * 0.37282, f = radius * 0.16906, g = radius * 0.07491
    let path = CGMutablePath()
    // One corner, reused through the four rotations of (along, across).
    func corner(_ p: (CGFloat, CGFloat) -> CGPoint) {
        path.addLine(to: p(a, 0))
        path.addCurve(to: p(d, g), control1: p(b, 0), control2: p(c, 0))
        path.addCurve(to: p(g, d), control1: p(e, f), control2: p(f, e))
        path.addCurve(to: p(0, a), control1: p(0, c), control2: p(0, b))
    }
    path.move(to: CGPoint(x: r.midX, y: r.minY))
    corner { CGPoint(x: r.maxX - $0, y: r.minY + $1) }
    corner { CGPoint(x: r.maxX - $1, y: r.maxY - $0) }
    corner { CGPoint(x: r.minX + $0, y: r.maxY - $1) }
    corner { CGPoint(x: r.minX + $1, y: r.minY + $0) }
    path.closeSubpath()
    return path
}

/// A voice arriving at a text caret: white bars, one glacier-blue insertion point.
func render(_ pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    ctx.scaleBy(x: scale, y: scale)

    // Plate: 824 pt on the 1024 grid, as in Apple's macOS template. One matte graphite.
    let plate = squircle(CGRect(x: 100, y: 100, width: 824, height: 824), 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 22 * scale, color: color(0x000000, 0.30))
    ctx.addPath(plate)
    ctx.setFillColor(color(0x242427))
    ctx.fillPath()
    ctx.restoreGState()

    if pixels >= 64 {
        // A crisp top edge: the plate minus itself moved down by three points.
        ctx.saveGState()
        ctx.addPath(plate)
        ctx.clip()
        ctx.addRect(CGRect(x: 0, y: 0, width: 1024, height: 1024))
        var down = CGAffineTransform(translationX: 0, y: -4)
        ctx.addPath(plate.copy(using: &down)!)
        ctx.setFillColor(color(0xFFFFFF, 0.22))
        ctx.fillPath(using: .evenOdd)
        ctx.restoreGState()
    }

    // Small sizes drop one bar and thicken the rest.
    let small = pixels <= 32
    let bars: [(x: CGFloat, width: CGFloat, height: CGFloat)] = small
        ? [(-206, 64, 500), (-66, 84, 210), (74, 84, 390), (214, 84, 210)]
        : [(-218, 42, 468), (-108, 56, 168), (0, 56, 340), (108, 56, 232), (216, 56, 120)]
    for (index, bar) in bars.enumerated() {
        ctx.addPath(CGPath(roundedRect: CGRect(x: 512 + bar.x - bar.width / 2, y: 512 - bar.height / 2, width: bar.width, height: bar.height),
                           cornerWidth: bar.width / 2, cornerHeight: bar.width / 2, transform: nil))
        ctx.setFillColor(index == 0 ? color(0x64D2FF) : color(0xFFFFFF))
        ctx.fillPath()
    }
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

do {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("TinyDictateIcon-\(UUID().uuidString)")
    let iconset = work.appendingPathComponent("AppIcon.iconset")
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    for points in [16, 32, 128, 256, 512] {
        try render(points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
        try render(points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
    }
    let tool = Process()
    tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    tool.arguments = ["-c", "icns", iconset.path, "-o", output.path]
    try tool.run()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
} catch {
    FileHandle.standardError.write(Data("icon generation failed: \(error)\n".utf8))
    exit(1)
}
