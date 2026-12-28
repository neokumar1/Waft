import AppKit

/// What the menu bar item says, and a picture of it. The picture has room for the widest number, so nothing
/// in the menu bar moves when the numbers change. Only while every fan is off it's narrower.
struct MenuBarReading: Equatable {
    var temperature: String?
    /// One line per fan, for example "L" and "5,350 rpm".
    var fans: [Line] = []
    /// Whether to keep room for a temperature of 100 and more.
    var hasThreeDigits = false

    struct Line: Equatable {
        var name: String
        var speed: String
    }

    var isEmpty: Bool { temperature == nil && fans.isEmpty }

    private static let height: CGFloat = 22
    private static let gap: CGFloat = 6
    private static var large: NSFont { NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium) }
    private static var small: NSFont { NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium) }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat { ceil(size(text, font).width) }
    private static func size(_ text: String, _ font: NSFont) -> CGSize { (text as NSString).size(withAttributes: [.font: font]) }

    /// A single fan has room for full-size text.
    private var fanFont: NSFont { fans.count == 1 ? Self.large : Self.small }
    private var nameWidth: CGFloat { fans.map { Self.width($0.name, fanFont) }.max().map { $0 > 0 ? $0 + 3 : 0 } ?? 0 }
    private var temperatureWidth: CGFloat { temperature == nil ? 0 : Self.width(hasThreeDigits ? "000°" : "00°", Self.large) }
    private var fanWidth: CGFloat {
        guard !fans.isEmpty else { return 0 }
        return nameWidth + Self.width(fans.allSatisfy { $0.speed == FanNames.off } ? FanNames.off : "0,000 rpm", fanFont)
    }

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
