import AppKit
import RealityKit
import SwiftUI

/// Images drawn in code, so the project ships no artwork of its own or Apple's.
@MainActor
enum Textures {
    private nonisolated static func draw(_ width: Int, _ height: Int, _ body: (CGContext) -> Void) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        body(context)
        return context.makeImage()
    }

    static let white = draw(1, 1) { $0.setFillColor(CGColor(gray: 1, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 1, height: 1)) }

    static func texture(_ image: CGImage?, mipmaps: Bool = true) -> TextureResource? {
        image.flatMap { try? TextureResource(image: $0, options: .init(semantic: .color, mipmapsMode: mipmaps ? .allocateAndGenerateAll : .none)) }
    }

    /// Colours for moving air. Left to right is how solid it is, bottom to top how warm.
    /// Bright on a dark background, where strands add light. Deeper on a light one, where they can't.
    static let airOnDark = texture(airColoursOnDark, mipmaps: false)
    static let airOnLight = texture(airColoursOnLight, mipmaps: false)

    static let airColoursOnDark = air([
        (0, [0.10, 0.50, 1.00]), (0.22, [0.36, 0.52, 1.00]), (0.42, [0.78, 0.62, 0.92]),
        (0.62, [1.00, 0.48, 0.42]), (0.80, [1.00, 0.33, 0.28]), (1, [1.00, 0.20, 0.18]),
    ])
    static let airColoursOnLight = air([
        (0, [0.05, 0.42, 0.98]), (0.22, [0.27, 0.42, 0.96]), (0.42, [0.66, 0.46, 0.86]),
        (0.62, [0.95, 0.40, 0.38]), (0.80, [0.95, 0.26, 0.23]), (1, [0.88, 0.12, 0.13]),
    ])

    private static func air(_ stops: [(CGFloat, SIMD3<Double>)]) -> CGImage? {
        // A lookup table, not a picture: smaller copies would mix warm air into cool.
        draw(128, 128) { context in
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
        }
    }

    /// What a Mac's screen looks like: a picture behind round corners and the camera's housing.
    /// Lengths are millimetres.
    struct Screen: Sendable {
        var width: Float
        var height: Float
        /// How round the corners are. At the bottom they're square on every notched MacBook.
        var top: Float
        var bottom: Float
        var cutout: MacBody.Cutout?

        /// - Parameters:
        ///   - wallpaper: Fills the screen. Without one, Waft paints its own.
        ///   - scale: Pixels per millimetre. 5 is as many as macOS uses points, which is plenty in the app. 10 is what a Retina display has.
        func draw(_ wallpaper: CGImage?, scale: CGFloat = 5) -> CGImage? {
            let size = CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
            return Textures.draw(Int(size.width), Int(size.height)) { context in
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(CGRect(origin: .zero, size: size))
                let (high, low) = (CGFloat(top) * scale, CGFloat(bottom) * scale)
                context.addPath(Path(roundedRect: CGRect(origin: .zero, size: size),
                                     // Core Graphics counts up from the bottom, SwiftUI down from the top.
                                     cornerRadii: .init(topLeading: low, bottomLeading: high, bottomTrailing: high, topTrailing: low),
                                     style: .continuous).cgPath)
                context.clip()
                if let wallpaper {
                    context.interpolationQuality = .high
                    let fill = max(size.width / CGFloat(wallpaper.width), size.height / CGFloat(wallpaper.height))
                    let shown = CGSize(width: CGFloat(wallpaper.width) * fill, height: CGFloat(wallpaper.height) * fill)
                    context.draw(wallpaper, in: CGRect(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2, width: shown.width, height: shown.height))
                } else {
                    Self.paint(in: context, size)
                }
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                cutOut(of: context, size, scale)
            }
        }

        private func cutOut(of context: CGContext, _ size: CGSize, _ scale: CGFloat) {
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
                let w = 13.6 * scale, h = 7.3 * scale
                context.addPath(CGPath(roundedRect: CGRect(x: size.width / 2 - w / 2, y: size.height - h - 1.3 * scale, width: w, height: h),
                                       cornerWidth: h / 2, cornerHeight: h / 2, transform: nil))
                context.fillPath()
            case nil: break
            }
        }

        /// Waft's own picture: folds of moving air, cool at the top and warm at the bottom.
        fileprivate static func paint(in context: CGContext, _ size: CGSize) {
            let colors: [SIMD3<Double>] = [
                [0.05, 0.10, 0.38], [0.07, 0.20, 0.66], [0.15, 0.30, 0.90], [0.36, 0.30, 0.94], [0.58, 0.30, 0.90],
                [0.80, 0.32, 0.78], [0.94, 0.36, 0.58], [0.98, 0.48, 0.42], [0.99, 0.62, 0.36],
            ]
            func cg(_ color: SIMD3<Double>, _ light: Double) -> CGColor {
                let mixed = light > 0 ? color + (SIMD3(repeating: 1) - color) * light : color * (1 + light)
                return CGColor(srgbRed: mixed.x, green: mixed.y, blue: mixed.z, alpha: 1)
            }
            context.setFillColor(cg(colors[0], 0))
            context.fill(CGRect(origin: .zero, size: size))
            let steps = 60
            for (index, color) in colors.enumerated() {
                let share = Double(index) / Double(colors.count)
                func edge(_ t: Double) -> CGFloat {
                    let wave = sin(t * 4.1 + share * 5.2) * 0.12 + sin(t * 8.3 - share * 7.4) * 0.035
                    return size.height * CGFloat(1.12 - share * 1.02 - t * 0.16 + wave * (0.5 + share))
                }
                let fold = CGMutablePath()
                fold.move(to: CGPoint(x: 0, y: edge(0)))
                for step in 1...steps {
                    let t = Double(step) / Double(steps)
                    fold.addLine(to: CGPoint(x: size.width * CGFloat(t), y: edge(t)))
                }
                fold.addLine(to: CGPoint(x: size.width, y: 0))
                fold.addLine(to: .zero)
                fold.closeSubpath()
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: size.height * 0.012), blur: size.height * 0.07, color: CGColor(srgbRed: 0.02, green: 0.03, blue: 0.2, alpha: 0.55))
                context.addPath(fold)
                context.setFillColor(cg(color, 0))
                context.fillPath()
                context.restoreGState()
                context.saveGState()
                context.addPath(fold)
                context.clip()
                let next = colors[min(index + 1, colors.count - 1)]
                if let shade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [cg(color, 0.28), cg(color, 0), cg(next, -0.18)] as CFArray, locations: [0, 0.35, 1]) {
                    let high = max(edge(0.2), edge(0.8))
                    context.drawLinearGradient(shade, start: CGPoint(x: size.width * 0.15, y: high), end: CGPoint(x: size.width * 0.6, y: high - size.height * 0.4),
                                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
                context.restoreGState()
            }
        }
    }

    /// Waft's own picture for a screen, right into its corners.
    static func wallpaper(width: Int, height: Int) -> CGImage? {
        draw(width, height) { Screen.paint(in: $0, CGSize(width: width, height: height)) }
    }

    /// The light a screen throws onto the deck in front of it: the picture upside down, blurred,
    /// and fading towards the person using it. Fainter on the dark keys.
    /// - Parameter keys: Where the keyboard is, from 0 to 1 across and down the deck.
    nonisolated static func glow(of picture: CGImage, keys: CGRect) -> CGImage? {
        let width = 128, height = 88
        guard let small = draw(8, 6, { context in
            context.interpolationQuality = .high
            context.draw(picture, in: CGRect(x: 0, y: 0, width: 8, height: 6))
        }) else { return nil }
        return draw(width, height) { context in
            context.interpolationQuality = .high
            context.saveGState()
            // The bottom of the picture is nearest to the deck.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            context.draw(small, in: CGRect(x: 0, y: 0, width: width, height: height))
            context.restoreGState()
            context.setBlendMode(.destinationIn)
            for row in 0..<height {
                let near = Double(row) / Double(height - 1)
                // Right at the hinge the screen is too high up to reach the deck.
                let reaches = min((1 - near) / 0.07, 1)
                context.setFillColor(CGColor(gray: 0, alpha: 0.34 * pow(near, 2.2) * reaches))
                context.fill(CGRect(x: 0, y: row, width: width, height: 1))
            }
            context.setFillColor(CGColor(gray: 0, alpha: 0.14))
            context.clip(to: CGRect(x: keys.minX * CGFloat(width), y: (1 - keys.maxY) * CGFloat(height), width: keys.width * CGFloat(width), height: keys.height * CGFloat(height)))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// The letters on the keys, clear in between.
    static func legends(_ keyboard: Keyboard, ink: NSColor) -> TextureResource? {
        let scale: CGFloat = 8
        return texture(draw(Int(keyboard.size.width * scale), Int(keyboard.size.height * scale)) { context in
            // The keyboard is laid out from its middle, with y pointing down.
            context.translateBy(x: keyboard.size.width / 2 * scale, y: keyboard.size.height / 2 * scale)
            context.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            keyboard.drawLegends(ink)
            NSGraphicsContext.restoreGraphicsState()
        })
    }

    /// Rows of small holes, for speaker grilles and vents.
    static func holes(width: Float, height: Float, pitch: Float, radius: Float) -> TextureResource? {
        let scale: CGFloat = pitch < 2 ? 12 : 8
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

    /// Upright slats with gaps between them.
    static func slats(width: Float, height: Float, pitch: Float) -> TextureResource? {
        let scale: CGFloat = 12
        return texture(draw(Int(CGFloat(width) * scale), Int(CGFloat(height) * scale)) { context in
            context.setFillColor(CGColor(gray: 0.012, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(width) * scale, height: CGFloat(height) * scale))
            context.setFillColor(CGColor(gray: 0.13, alpha: 1))
            for index in 0..<Int((width / pitch).rounded()) {
                context.fill(CGRect(x: CGFloat(Float(index) * pitch) * scale, y: 0, width: CGFloat(pitch * 0.38) * scale, height: CGFloat(height) * scale))
            }
        })
    }

    /// The Mac Pro's front and back: rows of eight and seven round hollows, each open where it meets the ones behind it.
    /// Only shadows, so the metal behind still catches the light.
    static func lattice(width: Float, height: Float, gap: CGRect?) -> TextureResource? {
        let scale: CGFloat = 5, pitch: CGFloat = 22.9, step = pitch * 0.866, radius: CGFloat = 9.85, rows = 21
        return texture(draw(Int(CGFloat(width) * scale), Int(CGFloat(height) * scale)) { context in
            context.scaleBy(x: scale, y: scale)
            let low = (CGFloat(height) - CGFloat(rows - 1) * step) / 2
            let shades = [0.0, 0.30, 0.74].map { CGColor(gray: 0, alpha: $0) } as CFArray
            guard let hollow = CGGradient(colorsSpace: nil, colors: shades, locations: [0, 0.65, 1]) else { return }
            for row in 0..<rows {
                let columns = row.isMultiple(of: 2) ? 8 : 7
                for column in 0..<columns {
                    let middle = CGPoint(x: CGFloat(width) / 2 + (CGFloat(column) - CGFloat(columns - 1) / 2) * pitch, y: low + CGFloat(row) * step)
                    context.saveGState()
                    context.addEllipse(in: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2))
                    context.clip()
                    context.drawRadialGradient(hollow, startCenter: middle, startRadius: 0, endCenter: middle, endRadius: radius, options: [])
                    context.setFillColor(CGColor(gray: 0.01, alpha: 0.96))
                    // Up, down to the left and down to the right. Those along the edge have no neighbour there.
                    let turns: [(CGFloat, Bool)] = [(.pi / 2, row < rows - 1), (.pi * 7 / 6, columns == 7 || column > 0), (-.pi / 6, columns == 7 || column < 7)]
                    for (turn, isOpen) in turns where isOpen {
                        context.saveGState()
                        context.translateBy(x: middle.x + cos(turn) * radius * 0.64, y: middle.y + sin(turn) * radius * 0.64)
                        context.rotate(by: turn)
                        context.fillEllipse(in: CGRect(x: -radius * 0.34, y: -radius * 0.51, width: radius * 0.68, height: radius * 1.02))
                        context.restoreGState()
                    }
                    context.restoreGState()
                }
            }
            if let gap {
                context.addPath(CGPath(roundedRect: gap, cornerWidth: 8, cornerHeight: 8, transform: nil))
                context.clip()
                context.clear(gap)
            }
        })
    }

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

    /// One soft light in the studio. Angles are degrees: a turn of 0 is in front of the Mac and
    /// 90 to its right, and a rise of 90 is straight up.
    private struct Light: Sendable {
        var turn: Float, rise: Float
        var width: Float, height: Float
        /// How far its edge takes to fade.
        var soft: Float
        var level: Float

        func reaching(_ turn: Float, _ rise: Float) -> Float {
            let across = abs((turn - self.turn).remainder(dividingBy: 360)) * cos(rise * .pi / 180)
            let gap = length(SIMD2(max(across - width / 2, 0), max(abs(rise - self.rise) - height / 2, 0)))
            let t = max(1 - gap / soft, 0)
            return level * t * t * (3 - 2 * t)
        }
    }

    /// A photo studio, as the light that arrives from every direction.
    @concurrent nonisolated static func studio() async -> CGImage? {
        let lights = [
            // A window behind to the left, which shades the deck from one corner to the other.
            Light(turn: -140, rise: 42, width: 50, height: 22, soft: 46, level: 1.05),
            Light(turn: 0, rise: 84, width: 40, height: 6, soft: 34, level: 0.06),
            // The room in front, which the front edge faces.
            Light(turn: 0, rise: -6, width: 110, height: 18, soft: 26, level: 0.55),
            // Tall and narrow, for the streaks where the corners turn.
            Light(turn: -47, rise: 2, width: 7, height: 26, soft: 13, level: 2.3),
            Light(turn: 52, rise: 4, width: 10, height: 26, soft: 14, level: 1.7),
            Light(turn: 118, rise: 24, width: 16, height: 30, soft: 24, level: 0.9),
        ]
        let width = 512, height = 256
        var pixels: [Float] = []
        pixels.reserveCapacity(width * height * 4)
        for row in 0..<height {
            let rise = 90 - (Float(row) + 0.5) / Float(height) * 180
            // A pale desk below and a brighter ceiling above.
            let room = rise < 0 ? 0.34 + 0.24 * min(-rise / 22, 1) : 0.34 + 0.30 * min(rise / 70, 1)
            // The desk is darker right in front, which draws the line along a rounded lower edge.
            let shade = 0.32 * exp(-pow((rise + 52) / 17, 2))
            for column in 0..<width {
                // The middle of the picture is behind the Mac.
                let turn = 360 * (1 - (Float(column) + 0.5) / Float(width))
                let value = lights.reduce(room - shade * (0.5 + 0.5 * cos(turn * .pi / 180))) { $0 + $1.reaching(turn, rise) }
                pixels += [value, value, value * 1.015, 1]
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let data = CGDataProvider(data: pixels.withUnsafeBufferPointer { Data(buffer: $0) } as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        return CGImage(width: width, height: height, bitsPerComponent: 32, bitsPerPixel: 128, bytesPerRow: width * 16, space: space, bitmapInfo: info,
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The shadow under a Mac: dark and tight where it meets the desk, and wide and faint around it.
    /// - Parameter margin: How far the picture reaches past the footprint, in millimetres.
    static func shadow(width: Float, depth: Float, radius: Float, margin: Float) -> TextureResource? {
        let scale: Float = 0.5
        let columns = Int((width + margin * 2) * scale), rows = Int((depth + margin * 2) * scale)
        var pixels: [UInt8] = []
        pixels.reserveCapacity(columns * rows * 4)
        for row in 0..<rows {
            for column in 0..<columns {
                let x = abs((Float(column) + 0.5) / scale - width / 2 - margin), z = abs((Float(row) + 0.5) / scale - depth / 2 - margin)
                let corner = SIMD2(max(x - width / 2 + radius, 0), max(z - depth / 2 + radius, 0))
                let away = max(length(corner) - radius, 0)
                let edge = max(1 - away / margin, 0)
                let alpha = (0.46 * exp(-away / 7) + 0.30 * exp(-away / 42)) * edge * edge
                pixels += [0, 0, 0, UInt8(min(max(alpha, 0), 1) * 255)]
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return texture(CGImage(width: columns, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: columns * 4, space: space,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
                               shouldInterpolate: true, intent: .defaultIntent))
    }
}
