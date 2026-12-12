import AppKit

let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns"

func rgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func rounded(_ bounds: CGRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
}

func gradient(_ shape: NSBezierPath, _ colors: [UInt32], angle: CGFloat = -90) {
    NSGradient(colors: colors.map(rgb))?.draw(in: shape, angle: angle)
}

func stroke(_ shape: NSBezierPath, _ color: NSColor, _ width: CGFloat) {
    color.setStroke()
    shape.lineWidth = width
    shape.stroke()
}

func shadow(_ path: NSBezierPath, offset: CGFloat, blur: CGFloat, opacity: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(opacity)
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = CGSize(width: 0, height: -offset)
    shadow.set()
    NSColor.black.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
}

/// Original pushpin silhouette in a 400-unit key. A single continuous outline
/// keeps the point and the two flanges recognizable at Dock and Finder sizes.
func pin() {
    NSGraphicsContext.saveGraphicsState()
    let transform = NSAffineTransform()
    transform.translateX(by: 0, yBy: 23)
    transform.rotate(byDegrees: -30)
    transform.concat()
    let path = NSBezierPath()
    path.move(to: CGPoint(x: -72, y: 101))
    path.curve(to: CGPoint(x: -55, y: 120),
               controlPoint1: CGPoint(x: -72, y: 114), controlPoint2: CGPoint(x: -66, y: 120))
    path.line(to: CGPoint(x: 55, y: 120))
    path.curve(to: CGPoint(x: 72, y: 101),
               controlPoint1: CGPoint(x: 66, y: 120), controlPoint2: CGPoint(x: 72, y: 114))
    path.curve(to: CGPoint(x: 46, y: 78),
               controlPoint1: CGPoint(x: 72, y: 87), controlPoint2: CGPoint(x: 63, y: 80))
    path.line(to: CGPoint(x: 52, y: 18))
    path.curve(to: CGPoint(x: 94, y: -24),
               controlPoint1: CGPoint(x: 76, y: 9), controlPoint2: CGPoint(x: 94, y: -6))
    path.curve(to: CGPoint(x: 79, y: -39),
               controlPoint1: CGPoint(x: 94, y: -33), controlPoint2: CGPoint(x: 89, y: -39))
    path.line(to: CGPoint(x: 15, y: -39))
    path.line(to: CGPoint(x: 9, y: -116))
    path.curve(to: CGPoint(x: -9, y: -116),
               controlPoint1: CGPoint(x: 7, y: -135), controlPoint2: CGPoint(x: -7, y: -135))
    path.line(to: CGPoint(x: -15, y: -39))
    path.line(to: CGPoint(x: -79, y: -39))
    path.curve(to: CGPoint(x: -94, y: -24),
               controlPoint1: CGPoint(x: -89, y: -39), controlPoint2: CGPoint(x: -94, y: -33))
    path.curve(to: CGPoint(x: -52, y: 18),
               controlPoint1: CGPoint(x: -94, y: -6), controlPoint2: CGPoint(x: -76, y: 9))
    path.line(to: CGPoint(x: -46, y: 78))
    path.curve(to: CGPoint(x: -72, y: 101),
               controlPoint1: CGPoint(x: -63, y: 80), controlPoint2: CGPoint(x: -72, y: 87))
    path.close()
    stroke(path, NSColor.white.withAlphaComponent(0.46), 5)
    gradient(path, [0x34220F, 0x533110])
    NSGraphicsContext.restoreGraphicsState()
}

func key(x: CGFloat, y: CGFloat, width: CGFloat, angle: CGFloat, letter: String?, scale: CGFloat) {
    NSGraphicsContext.saveGraphicsState()
    let transform = NSAffineTransform()
    transform.translateX(by: x, yBy: y)
    transform.rotate(byDegrees: angle)
    transform.scale(by: width / 400)
    transform.concat()

    let gold = letter == nil
    let body = rounded(CGRect(x: -200, y: -200, width: 400, height: 400), 93)
    shadow(body, offset: 19 * scale, blur: 32 * scale, opacity: 0.56)
    gradient(body, gold ? [0xFFE9BA, 0xFFC250, 0xA9540C] : [0xB1BDCE, 0x697685, 0x333B46])
    let bevel = rounded(CGRect(x: -198, y: -183, width: 396, height: 380), 91)
    gradient(bevel, gold ? [0xFFFAE1, 0xFFD67F, 0xEC8A1A] : [0xD6DEEB, 0x8995A6, 0x46515F])
    // Reflected light on the two shoulders of the cap.
    let clear = NSColor.white.withAlphaComponent(0)
    let light = NSColor.white.withAlphaComponent(gold ? 0.27 : 0.15)
    NSGradient(colors: [clear, light, clear, clear, clear, light, clear])?.draw(in: bevel, angle: 0)
    let face = rounded(CGRect(x: -180, y: -142, width: 360, height: 329), 76)
    gradient(face, gold ? [0xFFD576, 0xFFE09B, 0xFFB535] : [0x677486, 0x7C899B, 0x515E72])
    NSGradient(starting: light, ending: clear)?.draw(in: face, relativeCenterPosition: CGPoint(x: -0.5, y: 0.4))
    stroke(face, NSColor.white.withAlphaComponent(gold ? 0.62 : 0.31), 4)
    stroke(body, NSColor.black.withAlphaComponent(0.20), 3)
    if let letter {
        if scale >= 0.06 {
            let text = NSAttributedString(string: letter, attributes: [
                .font: NSFont.systemFont(ofSize: 176, weight: .bold),
                .foregroundColor: rgb(0xF5F7FB)
            ])
            let size = text.size()
            let center: CGFloat = x < 512 ? -40 : 40
            text.draw(at: CGPoint(x: center - size.width / 2, y: 23 - size.height / 2))
        }
    } else {
        pin()
    }
    NSGraphicsContext.restoreGraphicsState()
}

/// Render each representation directly. Small icons keep the three-key
/// silhouette and simplify the secondary legends instead of scaling a PNG.
func render(pixels: Int) -> Data {
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError("Cannot create icon context") }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    let scale = CGFloat(pixels) / 1024
    context.cgContext.scaleBy(x: scale, y: scale)
    let body = rounded(CGRect(x: 42, y: 42, width: 940, height: 940), 212)
    shadow(body, offset: 12 * scale, blur: 18 * scale, opacity: 0.26)
    gradient(body, [0x444D5C, 0x2D333F, 0x161922])
    NSGradient(starting: rgb(0xA1B4D2).withAlphaComponent(0.29), ending: NSColor.clear)?
        .draw(in: body, relativeCenterPosition: CGPoint(x: -0.35, y: 0.92))
    stroke(body, NSColor.black.withAlphaComponent(0.4), 4)
    let edge = rounded(CGRect(x: 47, y: 47, width: 930, height: 930), 207)
    stroke(edge, NSColor.white.withAlphaComponent(0.19), 5)
    key(x: 236, y: 487, width: 279, angle: 10, letter: "A", scale: scale)
    key(x: 788, y: 487, width: 279, angle: -10, letter: "文", scale: scale)
    key(x: 512, y: 530, width: pixels <= 32 ? 481 : 438, angle: 0, letter: nil, scale: scale)
    guard let data = bitmap.representation(using: .png, properties: [:]) else { fatalError("Cannot render icon") }
    return data
}

func package() throws -> Int32 {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let iconset = directory.appendingPathComponent("KeyPin.iconset")
    try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    for points in [16, 32, 128, 256, 512] {
        for density in [1, 2] {
            let name = "icon_\(points)x\(points)" + (density == 2 ? "@2x" : "") + ".png"
            try render(pixels: points * density).write(to: iconset.appendingPathComponent(name))
        }
    }
    let iconutil = Process()
    iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    iconutil.arguments = ["-c", "icns", iconset.path, "-o", output]
    try iconutil.run()
    iconutil.waitUntilExit()
    return iconutil.terminationStatus
}

exit(try package())
