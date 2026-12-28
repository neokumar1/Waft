import AppKit

/// What the menu bar item says, and a picture of it. The picture is always as wide as
/// the widest reading, so nothing in the menu bar moves when the numbers change.
struct MenuBarReading: Equatable {
    var temperature: String?
    /// One line per fan, for example "L" and "5,350 rpm".
    var fans: [Line] = []

    struct Line: Equatable {
        var name: String
        var speed: String
    }

    var isEmpty: Bool { temperature == nil && fans.isEmpty }

    private static let height: CGFloat = 22
    private static let gap: CGFloat = 6
    private static var large: NSFont { NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium) }
    private static var small: NSFont { NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium) }
    // No reading is wider than these.
    private static let widestTemperature = ceil(size("000°", large).width)
    private static let widestSpeeds = (large: ceil(size("0,000 rpm", large).width), small: ceil(size("0,000 rpm", small).width))

    private static func size(_ text: String, _ font: NSFont) -> CGSize { (text as NSString).size(withAttributes: [.font: font]) }

    /// A single fan has room for full-size text.
    private var fanFont: NSFont { fans.count == 1 ? Self.large : Self.small }
    private var nameWidth: CGFloat { fans.map { Self.size($0.name, fanFont).width }.max().map { $0 > 0 ? ceil($0) + 3 : 0 } ?? 0 }
    private var temperatureWidth: CGFloat { temperature == nil ? 0 : Self.widestTemperature }
    private var fanWidth: CGFloat { fans.isEmpty ? 0 : nameWidth + (fans.count == 1 ? Self.widestSpeeds.large : Self.widestSpeeds.small) }

    var width: CGFloat { temperatureWidth + fanWidth + (temperature != nil && !fans.isEmpty ? Self.gap : 0) }

    /// A template, so macOS colours it for light, dark and tinted menu bars.
    var image: NSImage {
        let image = NSImage(size: CGSize(width: width, height: Self.height), flipped: false) { _ in
            func draw(_ text: String, _ font: NSFont, right: CGFloat? = nil, left: CGFloat = 0, middle: CGFloat) {
                let size = Self.size(text, font)
                // Centre the digits rather than the line, which has room for descenders.
                let baseline = middle - font.capHeight / 2 + font.descender
                (text as NSString).draw(at: CGPoint(x: right.map { $0 - size.width } ?? left, y: baseline),
                                        withAttributes: [.font: font, .foregroundColor: NSColor.black])
            }
            if let temperature { draw(temperature, Self.large, right: temperatureWidth, middle: Self.height / 2) }
            let left = width - fanWidth
            let step: CGFloat = 10
            for (index, line) in fans.enumerated() {
                let middle = Self.height / 2 + (CGFloat(fans.count - 1) / 2 - CGFloat(index)) * step
                draw(line.name, fanFont, left: left, middle: middle)
                draw(line.speed, fanFont, right: width, middle: middle)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
