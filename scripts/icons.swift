import AppKit

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
}

func savePNG(_ size: Int, to url: URL, draw: (NSRect) -> Void) throws {
    let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let bounds = NSRect(x: 0, y: 0, width: size, height: size)
    NSColor.clear.setFill()
    bounds.fill(using: .copy)
    draw(bounds)
    NSGraphicsContext.restoreGraphicsState()
    try bitmap.representation(using: .png, properties: [:])!.write(to: url)
}

func appIcon(_ bounds: NSRect) {
    let scale = bounds.width / 1024
    NSGraphicsContext.current?.cgContext.scaleBy(x: scale, y: scale)

    let backdrop = NSBezierPath(
        roundedRect: NSRect(x: 102, y: 102, width: 820, height: 820), xRadius: 190, yRadius: 190
    )
    NSGradient(starting: color(0.18, 0.37, 0.29), ending: color(0.11, 0.25, 0.20))?.draw(in: backdrop, angle: 270)

    let sheet = NSBezierPath(
        roundedRect: NSRect(x: 277, y: 233, width: 470, height: 558), xRadius: 57, yRadius: 57
    )
    color(0.96, 0.94, 0.85).setFill()
    sheet.fill()

    let details = color(0.17, 0.35, 0.27)
    details.setStroke()
    let letter = NSBezierPath()
    letter.lineWidth = 39
    letter.lineCapStyle = .round
    letter.lineJoinStyle = .round
    letter.move(to: NSPoint(x: 367, y: 443))
    letter.line(to: NSPoint(x: 367, y: 627))
    letter.line(to: NSPoint(x: 444, y: 532))
    letter.line(to: NSPoint(x: 521, y: 627))
    letter.line(to: NSPoint(x: 521, y: 443))
    letter.stroke()

    let arrow = NSBezierPath()
    arrow.lineWidth = 31
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 618, y: 619))
    arrow.line(to: NSPoint(x: 618, y: 482))
    arrow.move(to: NSPoint(x: 567, y: 532))
    arrow.line(to: NSPoint(x: 618, y: 481))
    arrow.line(to: NSPoint(x: 669, y: 532))
    arrow.stroke()

    color(0.56, 0.67, 0.56).setFill()
    NSBezierPath(roundedRect: NSRect(x: 351, y: 353, width: 322, height: 21), xRadius: 10, yRadius: 10).fill()
    NSBezierPath(roundedRect: NSRect(x: 351, y: 307, width: 206, height: 21), xRadius: 10, yRadius: 10).fill()
}

let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let symbols = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: symbols, withIntermediateDirectories: true)

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let url = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
        try savePNG(size * scale, to: url, draw: appIcon)
    }
}

let symbolNames = [
    "folder", "sidebar.left", "magnifyingglass", "arrow.clockwise", "chevron.up", "chevron.down",
    "xmark", "doc.text", "doc.on.doc", "arrow.down.doc"
]
for name in symbolNames {
    guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 51, weight: .medium)) else { continue }
    try savePNG(64, to: symbols.appendingPathComponent("\(name).png")) { bounds in
        let scale = 59 / max(symbol.size.width, symbol.size.height)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        let rectangle = NSRect(
            x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
            width: size.width, height: size.height
        )
        symbol.draw(in: rectangle)
    }
}
