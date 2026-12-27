// Draws the app icon. Run with: make icon
import AppKit

func render(_ pixels: Int) -> Data? {
    let space = CGColorSpace(name: CGColorSpace.displayP3)!
    guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let unit = CGFloat(pixels) / 1024
    context.scaleBy(x: unit, y: unit)
    func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }

    // Apple's macOS icon grid: an 824 point tile with continuous corners.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185).cgPath
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10 * unit), blur: 22 * unit, color: color(0, 0, 0, 0.3))
    context.addPath(shape)
    context.setFillColor(color(0.2, 0.5, 0.8))
    context.fillPath()
    context.restoreGState()
    context.addPath(shape)
    context.clip()
    let sky = CGGradient(colorsSpace: space, colors: [color(0.52, 0.80, 0.97), color(0.13, 0.42, 0.83)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(sky, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // Three broad blades that read as a fan and as moving air.
    let blade = CGMutablePath()
    blade.move(to: CGPoint(x: 0, y: 40))
    blade.addCurve(to: CGPoint(x: 205, y: 262), control1: CGPoint(x: -14, y: 178), control2: CGPoint(x: 76, y: 284))
    blade.addCurve(to: CGPoint(x: 268, y: 70), control1: CGPoint(x: 306, y: 244), control2: CGPoint(x: 330, y: 140))
    blade.addCurve(to: CGPoint(x: 0, y: 40), control1: CGPoint(x: 196, y: -8), control2: CGPoint(x: 84, y: 6))
    blade.closeSubpath()
    context.translateBy(x: 512, y: 512)
    let light = CGGradient(colorsSpace: space, colors: [color(1, 1, 1, 0.98), color(1, 1, 1, 0.58)] as CFArray, locations: [0, 1])!
    for turn in 0..<3 {
        context.saveGState()
        context.rotate(by: CGFloat(turn) * 2 * .pi / 3)
        context.addPath(blade)
        context.clip()
        context.drawLinearGradient(light, start: CGPoint(x: 210, y: 270), end: CGPoint(x: 10, y: 10), options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
        context.restoreGState()
    }
    context.setFillColor(color(1, 1, 1))
    context.fillEllipse(in: CGRect(x: -46, y: -46, width: 92, height: 92))
    return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
}

let folder = URL(filePath: CommandLine.arguments[1])
for size in [16, 32, 128, 256, 512] {
    try render(size)?.write(to: folder.appending(path: "icon_\(size)x\(size).png"))
    try render(size * 2)?.write(to: folder.appending(path: "icon_\(size)x\(size)@2x.png"))
}
