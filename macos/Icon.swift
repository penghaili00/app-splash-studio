import AppKit

/// 本地构建时用几何图形绘制管理器自己的多尺寸图标，不捆绑任何目标应用图标。
func makeImage(size: Int) throws -> Data {
    guard let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let canvas = NSGraphicsContext(bitmapImageRep: image) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = canvas
    canvas.cgContext.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let square = NSBezierPath(roundedRect: NSRect(x: 94, y: 94, width: 836, height: 836), xRadius: 190, yRadius: 190)
    NSGradient(starting: NSColor(srgbRed: 0.38, green: 0.28, blue: 0.97, alpha: 1),
               ending: NSColor(srgbRed: 0.08, green: 0.23, blue: 0.72, alpha: 1))?.draw(in: square, angle: -60)
    let back = NSBezierPath(roundedRect: NSRect(x: 325, y: 391, width: 475, height: 355), xRadius: 63, yRadius: 63)
    NSColor(srgbRed: 0.45, green: 0.9, blue: 1, alpha: 1).setFill()
    back.fill()
    let front = NSBezierPath(roundedRect: NSRect(x: 222, y: 278, width: 492, height: 360), xRadius: 68, yRadius: 68)
    NSColor.white.setFill()
    front.fill()
    let play = NSBezierPath()
    play.move(to: NSPoint(x: 418, y: 540))
    play.line(to: NSPoint(x: 418, y: 376))
    play.line(to: NSPoint(x: 558, y: 458))
    play.close()
    play.lineWidth = 28
    play.lineJoinStyle = .round
    NSColor(srgbRed: 0.23, green: 0.28, blue: 0.89, alpha: 1).set()
    play.fill()
    play.stroke()
    guard let data = image.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    return data
}

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try makeImage(size: base * scale).write(to: directory.appendingPathComponent(name))
    }
}
