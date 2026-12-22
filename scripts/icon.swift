import AppKit
import Foundation

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = base * scale
        let pixels = CGFloat(side)
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: pixels / 1024, y: pixels / 1024)
        let box = NSRect(x: 96, y: 96, width: 832, height: 832)
        let tile = NSBezierPath(roundedRect: box, xRadius: 194, yRadius: 194)
        NSGradient(
            starting: NSColor(srgbRed: 0.09, green: 0.59, blue: 0.48, alpha: 1),
            ending: NSColor(srgbRed: 0.015, green: 0.26, blue: 0.245, alpha: 1))!.draw(in: tile, angle: -76)
        for (i, h) in [145, 294, 456, 330, 165].enumerated() {
            let height = CGFloat(h)
            let bar = NSBezierPath(
                roundedRect: NSRect(x: CGFloat(212 + i * 130), y: 520 - height / 2, width: 80, height: height),
                xRadius: 40, yRadius: 40)
            (i == 2 ? NSColor(srgbRed: 0.58, green: 1, blue: 0.81, alpha: 1) : NSColor.white).setFill()
            bar.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(base)x\(base)" + (scale == 1 ? "" : "@2x") + ".png"
        try bitmap.representation(using: .png, properties: [:])!.write(
            to: destination.appendingPathComponent(name))
    }
}
