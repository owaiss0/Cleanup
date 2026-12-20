import AppKit

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let canvas = NSSize(width: 1024, height: 1024)
let artwork = NSImage(size: canvas, flipped: false) { _ in
    let tile = NSBezierPath(roundedRect: NSRect(x: 104, y: 104, width: 816, height: 816), xRadius: 183, yRadius: 183)
    let pine = NSColor(srgbRed: 0.08, green: 0.29, blue: 0.23, alpha: 1)
    let fern = NSColor(srgbRed: 0.23, green: 0.51, blue: 0.39, alpha: 1)
    NSGradient(starting: pine, ending: fern)?.draw(in: tile, angle: 55)
    NSColor.white.withAlphaComponent(0.14).setStroke()
    tile.lineWidth = 4
    tile.stroke()

    let folder = NSBezierPath()
    folder.move(to: NSPoint(x: 323, y: 646))
    folder.line(to: NSPoint(x: 422, y: 646))
    folder.curve(to: NSPoint(x: 497, y: 604), controlPoint1: NSPoint(x: 459, y: 646),
                 controlPoint2: NSPoint(x: 480, y: 604))
    folder.line(to: NSPoint(x: 702, y: 604))
    folder.curve(to: NSPoint(x: 747, y: 559), controlPoint1: NSPoint(x: 728, y: 604),
                 controlPoint2: NSPoint(x: 747, y: 585))
    folder.line(to: NSPoint(x: 747, y: 379))
    folder.curve(to: NSPoint(x: 702, y: 334), controlPoint1: NSPoint(x: 747, y: 353),
                 controlPoint2: NSPoint(x: 728, y: 334))
    folder.line(to: NSPoint(x: 323, y: 334))
    folder.curve(to: NSPoint(x: 278, y: 379), controlPoint1: NSPoint(x: 297, y: 334),
                 controlPoint2: NSPoint(x: 278, y: 353))
    folder.line(to: NSPoint(x: 278, y: 601))
    folder.curve(to: NSPoint(x: 323, y: 646), controlPoint1: NSPoint(x: 278, y: 627),
                 controlPoint2: NSPoint(x: 297, y: 646))
    folder.close()
    let mint = NSColor(srgbRed: 0.80, green: 0.96, blue: 0.88, alpha: 1)
    NSGradient(starting: mint, ending: mint.blended(withFraction: 0.24, of: fern) ?? mint)?.draw(in: folder, angle: -90)
    let minus = NSBezierPath(roundedRect: NSRect(x: 441, y: 455, width: 142, height: 26), xRadius: 13, yRadius: 13)
    pine.setFill()
    minus.fill()
    return true
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = size * scale
        let representation = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: representation)
        artwork.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 1 ? "" : "@2x"
        let url = directory.appending(path: "icon_\(size)x\(size)\(suffix).png")
        try representation.representation(using: .png, properties: [:])!.write(to: url)
    }
}
