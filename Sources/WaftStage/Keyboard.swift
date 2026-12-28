import AppKit
import SwiftUI

/// The US keyboard on Apple's notebooks. Lengths are millimetres from the middle of the keyboard.
struct Keyboard {
    enum Legend {
        case letter(String)
        /// The shifted symbol above the plain one.
        case pair(String, String)
        /// Words sit in a lower corner of their key.
        case word(String, isRight: Bool)
        /// A symbol above the key's F number.
        case function(symbol: String, number: Int)
        case modifier(symbol: String, word: String, isRight: Bool)
        case arrow(degrees: CGFloat)
        case touchID
        case blank
    }

    struct Key {
        var frame: CGRect
        var legend: Legend
    }

    /// Keys sit closer together from front to back than from side to side.
    static let pitch = CGSize(width: 19.05, height: 18)
    static let gap: CGFloat = 1.9

    let keys: [Key]
    /// The tray around the keys.
    let size: CGSize

    init(functionRow: MacBody.FunctionRow) {
        let symbols = ["sun.min", "sun.max", "rectangle.3.group", "magnifyingglass", "microphone", "moon", "backward", "playpause", "forward",
                       "speaker.slash", "speaker.wave.1", "speaker.wave.3"]
        let functions = symbols.enumerated().map { Legend.function(symbol: $0.element, number: $0.offset + 1) }
        // In small steps with their types written out, because older compilers give up on one long list.
        typealias Row = [(CGFloat, Legend)]
        func word(_ width: CGFloat, _ text: String, isRight: Bool = false) -> Row { [(width, .word(text, isRight: isRight))] }
        func modifier(_ width: CGFloat, _ symbol: String, _ text: String, isRight: Bool = false) -> Row {
            [(width, .modifier(symbol: symbol, word: text, isRight: isRight))]
        }
        func letters(_ text: String) -> Row { text.map { (1, .letter(String($0))) } }
        func pairs(_ text: String) -> Row { text.split(separator: " ").map { (1, .pair(String($0.first!), String($0.last!))) } }
        func functionKeys(_ width: CGFloat) -> Row {
            var row = word(width == 1 ? 1.5 : width, "esc")
            row += functions.map { (width, $0) }
            row.append((width, .touchID))
            return row
        }
        let topRow: Row
        switch functionRow {
        case .full: topRow = functionKeys(1)
        case .half: topRow = functionKeys(14.5 / 14)
        case .touchBar: topRow = [(1, .word("esc", isRight: false)), (12.3, .blank), (1.2, .touchID)]
        }
        var numbers: Row = pairs("~` !1 @2 #3 $4 %5 ^6 &7 *8 (9 )0 _- +=")
        numbers += word(1.5, "delete", isRight: true)
        var upper: Row = word(1.5, "tab")
        upper += letters("QWERTYUIOP")
        upper += pairs("{[ }] |\\")
        var home: Row = word(1.75, "caps lock")
        home += letters("ASDFGHJKL")
        home += pairs(":; \"'")
        home += word(1.75, "return", isRight: true)
        var lower: Row = word(2.25, "shift")
        lower += letters("ZXCVBNM")
        lower += pairs("<, >. ?/")
        lower += word(2.25, "shift", isRight: true)
        var bottom: Row = modifier(1, "globe", "fn")
        bottom += modifier(1, "control", "control")
        bottom += modifier(1, "option", "option")
        bottom += modifier(1.25, "command", "command")
        bottom.append((5, .blank))
        bottom += modifier(1.25, "command", "command", isRight: true)
        bottom += modifier(1, "option", "option", isRight: true)
        let rows: [(height: CGFloat, keys: Row)] = [
            (functionRow == .full ? 1 : 0.62, topRow), (1, numbers), (1, upper), (1, home), (1, lower), (1, bottom),
        ]
        let pitch = Self.pitch, width = 14.5 * pitch.width, height = rows.reduce(0) { $0 + $1.height } * pitch.height
        size = CGSize(width: width + 2.8, height: height + 2)
        var keys: [Key] = []
        func add(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ legend: Legend) {
            keys.append(Key(frame: CGRect(x: x, y: y, width: width, height: height).insetBy(dx: Self.gap / 2, dy: Self.gap / 2), legend: legend))
        }
        var y = -height / 2
        for row in rows {
            var x = -width / 2
            for (units, legend) in row.keys {
                add(x, y, units * pitch.width, row.height * pitch.height, legend)
                x += units * pitch.width
            }
            y += row.height * pitch.height
        }
        // The arrows are half as tall, and up and down share one key's space.
        let half = pitch.height / 2, left = width / 2 - 3 * pitch.width, top = height / 2 - pitch.height
        add(left, top + half, pitch.width, half, .arrow(degrees: 180))
        add(left + pitch.width, top, pitch.width, half + Self.gap / 3, .arrow(degrees: 90))
        add(left + pitch.width, top + half - Self.gap / 3, pitch.width, half + Self.gap / 3, .arrow(degrees: -90))
        add(left + pitch.width * 2, top + half, pitch.width, half, .arrow(degrees: 0))
        self.keys = keys
    }

    /// All the keys as one outline.
    var outline: Path {
        Path { path in
            for key in keys { path.addRoundedRect(in: key.frame, cornerSize: CGSize(width: 1.7, height: 1.7), style: .continuous) }
        }
    }

    /// Prints the legends, with y pointing down and the origin in the middle of the keyboard.
    func drawLegends(_ ink: NSColor) {
        for key in keys { Self.draw(key.legend, in: key.frame, ink) }
    }

    private static func draw(_ legend: Legend, in frame: CGRect, _ ink: NSColor) {
        func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .medium, at place: (CGSize) -> CGPoint) {
            let label = NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: ink])
            label.draw(at: place(label.size()))
        }
        func centred(_ string: String, size: CGFloat, y: CGFloat) {
            text(string, size: size) { CGPoint(x: frame.midX - $0.width / 2, y: y - $0.height / 2) }
        }
        func symbol(_ name: String, size: CGFloat, at center: CGPoint) {
            let style = NSImage.SymbolConfiguration(pointSize: size, weight: .medium).applying(.init(paletteColors: [ink]))
            guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(style) else { return }
            image.draw(in: CGRect(x: center.x - image.size.width / 2, y: center.y - image.size.height / 2, width: image.size.width, height: image.size.height),
                       from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let margin: CGFloat = 1.6
        func word(_ string: String, isRight: Bool) {
            text(string, size: 2.7) { CGPoint(x: isRight ? frame.maxX - margin - $0.width : frame.minX + margin, y: frame.maxY - margin * 0.7 - $0.height) }
        }
        switch legend {
        case .letter(let letter): centred(letter, size: 5, y: frame.midY)
        case .pair(let above, let below):
            centred(above, size: 4.1, y: frame.midY - 3)
            centred(below, size: 4.1, y: frame.midY + 3)
        case .word(let string, let isRight): word(string, isRight: isRight)
        case .function(let name, let number):
            if frame.height > 12 {
                symbol(name, size: 3.4, at: CGPoint(x: frame.midX, y: frame.midY - 2.2))
                centred("F\(number)", size: 2.4, y: frame.maxY - 3)
            } else {
                symbol(name, size: 3, at: CGPoint(x: frame.midX, y: frame.midY - 1.2))
                centred("F\(number)", size: 1.9, y: frame.maxY - 1.7)
            }
        case .modifier(let name, let string, let isRight):
            symbol(name, size: 2.9, at: CGPoint(x: isRight ? frame.minX + 3.4 : frame.maxX - 3.4, y: frame.minY + 3.6))
            word(string, isRight: isRight)
        case .arrow(let degrees):
            let turn = NSAffineTransform()
            turn.translateX(by: frame.midX, yBy: frame.midY)
            turn.rotate(byDegrees: -degrees)
            let triangle = NSBezierPath()
            triangle.move(to: CGPoint(x: 0.95, y: 0))
            triangle.line(to: CGPoint(x: -0.75, y: 1.05))
            triangle.line(to: CGPoint(x: -0.75, y: -1.05))
            triangle.close()
            triangle.transform(using: turn as AffineTransform)
            ink.setFill()
            triangle.fill()
        case .touchID:
            let side = min(frame.width, frame.height) - 2.4
            let ring = NSBezierPath(ovalIn: CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side))
            ring.lineWidth = 0.35
            ink.withAlphaComponent(0.22).setStroke()
            ring.stroke()
        case .blank: break
        }
    }
}
