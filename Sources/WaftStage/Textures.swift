import AppKit
import RealityKit
import SwiftUI

/// Images drawn in code, so the project ships no artwork of its own or Apple's.
@MainActor
enum Textures {
    private static func draw(_ width: Int, _ height: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        body(context)
        return context.makeImage()
    }

    private static func texture(_ image: CGImage?, mipmaps: Bool = true) -> TextureResource? {
        image.flatMap { try? TextureResource(image: $0, options: .init(semantic: .color, mipmapsMode: mipmaps ? .allocateAndGenerateAll : .none)) }
    }

    /// Colours for moving air. Left to right is how solid it is, bottom to top how warm.
    /// Bright on a dark background, where strands add light. Deeper on a light one, where they can't.
    static let airOnDark = air([
        (0, [0.10, 0.50, 1.00]), (0.22, [0.36, 0.52, 1.00]), (0.42, [0.78, 0.62, 0.92]),
        (0.62, [1.00, 0.48, 0.42]), (0.80, [1.00, 0.33, 0.28]), (1, [1.00, 0.20, 0.18]),
    ])
    static let airOnLight = air([
        (0, [0.05, 0.42, 0.98]), (0.22, [0.27, 0.42, 0.96]), (0.42, [0.66, 0.46, 0.86]),
        (0.62, [0.95, 0.40, 0.38]), (0.80, [0.95, 0.26, 0.23]), (1, [0.88, 0.12, 0.13]),
    ])

    private static func air(_ stops: [(CGFloat, SIMD3<Double>)]) -> TextureResource? {
        // A lookup table, not a picture: smaller copies would mix warm air into cool.
        return texture(draw(128, 128) { context in
            for x in 0..<128 {
                // Clear a little way in, so no edge pixel can land on something solid.
                let t = max(Double(x) / 127 - 0.06, 0) / 0.94
                // Eased, so a ribbon's edge melts away instead of ending.
                let alpha = t * t * (3 - 2 * t)
                let colors = stops.map { CGColor(srgbRed: $0.1.x, green: $0.1.y, blue: $0.1.z, alpha: alpha) } as CFArray
                guard let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: stops.map(\.0)) else { return }
                context.saveGState()
                context.clip(to: CGRect(x: x, y: 0, width: 1, height: 128))
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 128), options: [])
                context.restoreGState()
            }
        }, mipmaps: false)
    }

    /// A calm gradient for the Mac's screen, with its rounded corners and camera housing.
    /// - Parameters:
    ///   - top: The radius of the top corners.
    ///   - bottom: The radius of the bottom corners. Zero on every notched MacBook.
    static func screen(width: Float, height: Float, top: Float, bottom: Float, cutout: MacBody.Cutout?) -> TextureResource? {
        let scale: CGFloat = 4
        let size = CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
        return texture(draw(Int(size.width), Int(size.height)) { context in
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            let (high, low) = (CGFloat(top) * scale, CGFloat(bottom) * scale)
            context.addPath(Path(roundedRect: CGRect(origin: .zero, size: size),
                                 // Core Graphics counts up from the bottom, SwiftUI down from the top.
                                 cornerRadii: .init(topLeading: low, bottomLeading: high, bottomTrailing: high, topTrailing: low),
                                 style: .continuous).cgPath)
            context.clip()
            func gradient(_ colors: [(CGFloat, CGFloat, CGFloat, CGFloat)], from: CGPoint, to: CGPoint) {
                let list = colors.map { CGColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: $0.3) } as CFArray
                guard let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: list, locations: nil) else { return }
                context.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            gradient([(0.10, 0.17, 0.33, 1), (0.25, 0.42, 0.62, 1), (0.50, 0.60, 0.70, 1)],
                     from: CGPoint(x: size.width * 0.2, y: size.height), to: CGPoint(x: size.width * 0.75, y: 0))
            // Two broad drifts, like slow air.
            for (base, lift, alpha) in [(0.40, 0.26, 0.20), (0.20, 0.20, 0.26)] as [(CGFloat, CGFloat, CGFloat)] {
                let path = CGMutablePath()
                path.move(to: CGPoint(x: 0, y: size.height * base))
                path.addCurve(to: CGPoint(x: size.width, y: size.height * (base + lift * 0.7)),
                              control1: CGPoint(x: size.width * 0.35, y: size.height * (base + lift)),
                              control2: CGPoint(x: size.width * 0.6, y: size.height * (base - lift * 0.6)))
                path.addLine(to: CGPoint(x: size.width, y: 0))
                path.addLine(to: .zero)
                path.closeSubpath()
                context.addPath(path)
                context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha))
                context.fillPath()
            }
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            switch cutout {
            case .notch:
                // 185 by 32 points on a display with 5 points to the millimetre.
                let w = 37 * scale, h = 6.4 * scale, r = 2 * scale, flare = 1.2 * scale
                let left = size.width / 2 - w / 2, right = size.width / 2 + w / 2, edge = size.height
                context.move(to: CGPoint(x: left - flare, y: edge))
                context.addQuadCurve(to: CGPoint(x: left, y: edge - flare), control: CGPoint(x: left, y: edge))
                context.addLine(to: CGPoint(x: left, y: edge - h + r))
                context.addQuadCurve(to: CGPoint(x: left + r, y: edge - h), control: CGPoint(x: left, y: edge - h))
                context.addLine(to: CGPoint(x: right - r, y: edge - h))
                context.addQuadCurve(to: CGPoint(x: right, y: edge - h + r), control: CGPoint(x: right, y: edge - h))
                context.addLine(to: CGPoint(x: right, y: edge - flare))
                context.addQuadCurve(to: CGPoint(x: right + flare, y: edge), control: CGPoint(x: right, y: edge))
                context.fillPath()
            case .island:
                let w = 21 * scale, h = 5.6 * scale
                context.addPath(CGPath(roundedRect: CGRect(x: size.width / 2 - w / 2, y: size.height - h - 1.6 * scale, width: w, height: h),
                                       cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
                context.fillPath()
            case nil: break
            }
        })
    }

    /// Rows of small holes, for speaker grilles and the Mac Pro's lattice.
    static func holes(width: Float, height: Float, pitch: Float, radius: Float) -> TextureResource? {
        let scale: CGFloat = pitch < 4 ? 8 : 4
        return texture(draw(Int(CGFloat(width) * scale), Int(CGFloat(height) * scale)) { context in
            context.setFillColor(CGColor(gray: 0.02, alpha: 0.9))
            var row = 0
            var y = pitch / 2
            while y < height {
                var x = pitch / 2 + (row.isMultiple(of: 2) ? 0 : pitch / 2)
                while x < width - radius {
                    context.fillEllipse(in: CGRect(x: CGFloat(x - radius) * scale, y: CGFloat(y - radius) * scale,
                                                   width: CGFloat(radius * 2) * scale, height: CGFloat(radius * 2) * scale))
                    x += pitch
                }
                y += pitch * 0.866
                row += 1
            }
        })
    }

    static let shadow: TextureResource? = glow(CGColor(gray: 0, alpha: 1), power: 1.7)
    static let halo: TextureResource? = glow(CGColor(gray: 1, alpha: 1), power: 1.4)

    /// A soft spot that fades out from its centre.
    private static func glow(_ color: CGColor, power: Double) -> TextureResource? {
        texture(draw(256, 256) { context in
            let stops = 24
            let colors = (0...stops).compactMap { color.copy(alpha: pow(1 - Double($0) / Double(stops), power)) } as CFArray
            let locations = (0...stops).map { CGFloat($0) / CGFloat(stops) }
            guard let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: locations) else { return }
            context.drawRadialGradient(gradient, startCenter: CGPoint(x: 128, y: 128), startRadius: 0,
                                       endCenter: CGPoint(x: 128, y: 128), endRadius: 128, options: [])
        })
    }

    /// A photo studio: a dim room with a large soft light overhead and two at the sides.
    static func studio() -> CGImage? {
        let width = 1024, height = 512
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 32, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                          | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        func gray(_ value: CGFloat) -> CGColor {
            CGColor(colorSpace: space, components: [value, value, value * 1.02, 1]) ?? CGColor(gray: 1, alpha: 1)
        }
        // From floor to ceiling.
        for row in 0..<height {
            let t = CGFloat(row) / CGFloat(height)
            context.setFillColor(gray(0.14 + 0.36 * t))
            context.fill(CGRect(x: 0, y: row, width: width, height: 1))
        }
        func softbox(x: CGFloat, y: CGFloat, width w: CGFloat, height h: CGFloat, _ level: CGFloat) {
            for step in 0..<16 {
                let grow = CGFloat(16 - step) * 3
                let rect = CGRect(x: x - w / 2 - grow, y: y - h / 2 - grow, width: w + grow * 2, height: h + grow * 2)
                let value = 0.3 + (level - 0.3) * CGFloat(step + 1) / 16
                context.setFillColor(gray(value))
                context.addPath(CGPath(roundedRect: rect, cornerWidth: 24, cornerHeight: 24, transform: nil))
                context.fillPath()
            }
        }
        softbox(x: 512, y: 440, width: 700, height: 80, 1.25)
        softbox(x: 150, y: 300, width: 90, height: 190, 3.0)
        softbox(x: 860, y: 310, width: 130, height: 170, 2.2)
        return context.makeImage()
    }
}
