import AppKit

enum ArtworkError: Error {
    case missingOutputPath
    case renderingFailed
}

guard CommandLine.arguments.count == 2 else { throw ArtworkError.missingOutputPath }

let width = 560
let height = 380
let canvas = NSRect(x: 0, y: 0, width: width, height: height)
let arrowY: CGFloat = 132
let forest = NSColor(srgbRed: 0.07, green: 0.19, blue: 0.16, alpha: 1)
let pine = NSColor(srgbRed: 0.12, green: 0.29, blue: 0.24, alpha: 1)
let sage = NSColor(srgbRed: 0.43, green: 0.49, blue: 0.46, alpha: 1)
let mint = NSColor(srgbRed: 0.79, green: 0.94, blue: 0.87, alpha: 1)

func drawCentered(_ text: String, top: CGFloat, font: NSFont, color: NSColor) {
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
    let size = (text as NSString).size(withAttributes: attributes)
    let origin = NSPoint(x: (canvas.width - size.width) / 2, y: canvas.height - top - size.height)
    (text as NSString).draw(at: origin, withAttributes: attributes)
}

guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
    throw ArtworkError.renderingFailed
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
forest.setFill()
canvas.fill()
NSGradient(starting: forest, ending: pine)?.draw(in: canvas, angle: 20)

let tray = NSBezierPath(roundedRect: NSRect(x: 28, y: 44, width: 504, height: 170), xRadius: 20, yRadius: 20)
sage.setFill()
tray.fill()
mint.withAlphaComponent(0.25).setStroke()
tray.lineWidth = 1
tray.stroke()

drawCentered("Install Cleanup", top: 72, font: .systemFont(ofSize: 31, weight: .semibold), color: .white)
drawCentered("Drag Cleanup to Applications.", top: 116, font: .systemFont(ofSize: 15), color: mint)

let arrow = NSBezierPath()
arrow.move(to: NSPoint(x: 253, y: arrowY))
arrow.line(to: NSPoint(x: 305, y: arrowY))
arrow.move(to: NSPoint(x: 294, y: arrowY + 10))
arrow.line(to: NSPoint(x: 305, y: arrowY))
arrow.line(to: NSPoint(x: 294, y: arrowY - 10))
arrow.lineWidth = 3
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
mint.setStroke()
arrow.stroke()
NSGraphicsContext.restoreGraphicsState()

guard let data = bitmap.representation(using: .png, properties: [:]) else {
    throw ArtworkError.renderingFailed
}
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]), options: .atomic)
