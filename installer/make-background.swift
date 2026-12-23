// Draws the picture behind the install window of SSHEdit.dmg: an arrow from the app to the
// Applications folder and one line of help. Run it once after changing the design:
//   swift installer/make-background.swift
// It writes background.png (1x) and background@2x.png; build.sh joins them into one file.
import AppKit

let size = NSSize(width: 600, height: 380)

func render(scale: CGFloat, to path: String) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let srgb = { (v: CGFloat) in NSColor(srgbRed: v / 255, green: v / 255, blue: v / 255, alpha: 1) }

    // Soft light grey, like the background of a Finder window. Drawn with the origin at the
    // bottom left, while Finder places icons from the top left: icon centres sit at y = 170
    // from the top, so y = 210 here.
    NSGradient(starting: srgb(250), ending: srgb(232))!.draw(in: NSRect(origin: .zero, size: size), angle: -90)

    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 248, y: 210))
    arrow.line(to: NSPoint(x: 346, y: 210))
    arrow.move(to: NSPoint(x: 330, y: 224))
    arrow.line(to: NSPoint(x: 348, y: 210))
    arrow.line(to: NSPoint(x: 330, y: 196))
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    srgb(160).setStroke()
    arrow.stroke()

    let text = "Drag SSHEdit to Applications to install it." as NSString
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: srgb(110)]
    let textSize = text.size(withAttributes: attributes)
    text.draw(at: NSPoint(x: (size.width - textSize.width) / 2, y: 62), withAttributes: attributes)

    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
render(scale: 1, to: folder + "/background.png")
render(scale: 2, to: folder + "/background@2x.png")
