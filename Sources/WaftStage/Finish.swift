import AppKit

/// Enclosure colour, named after the CoreTypes artwork for the Mac's exact finish.
public struct Finish: Sendable, Equatable {
    public var name: String
    public var red: Double, green: Double, blue: Double
    public var isDark: Bool { (red + green + blue) / 3 < 0.35 }

    static let silver = Finish(name: "silver", red: 0.78, green: 0.785, blue: 0.79)

    /// Longest names first, so "space-black" wins over "black".
    static let all: [Finish] = [
        Finish(name: "space-black", red: 0.205, green: 0.20, blue: 0.21),
        Finish(name: "space-gray", red: 0.545, green: 0.555, blue: 0.585),
        Finish(name: "rose-gold", red: 0.80, green: 0.62, blue: 0.58),
        Finish(name: "starlight", red: 0.80, green: 0.765, blue: 0.70),
        Finish(name: "stardust", red: 0.80, green: 0.765, blue: 0.70),
        Finish(name: "midnight", red: 0.10, green: 0.125, blue: 0.17),
        Finish(name: "sky-blue", red: 0.67, green: 0.74, blue: 0.80),
        Finish(name: "indigo", red: 0.27, green: 0.31, blue: 0.47),
        Finish(name: "citrus", red: 0.85, green: 0.83, blue: 0.48),
        Finish(name: "blush", red: 0.86, green: 0.70, blue: 0.69),
        Finish(name: "silver", red: 0.78, green: 0.785, blue: 0.79),
        Finish(name: "yellow", red: 0.88, green: 0.70, blue: 0.30),
        Finish(name: "orange", red: 0.86, green: 0.45, blue: 0.30),
        Finish(name: "purple", red: 0.50, green: 0.48, blue: 0.72),
        Finish(name: "green", red: 0.30, green: 0.55, blue: 0.47),
        Finish(name: "pink", red: 0.84, green: 0.42, blue: 0.44),
        Finish(name: "blue", red: 0.28, green: 0.47, blue: 0.66),
        Finish(name: "gold", red: 0.82, green: 0.70, blue: 0.58),
        Finish(name: "red", red: 0.84, green: 0.42, blue: 0.44),
    ]

    /// - Parameter artwork: A CoreTypes identifier such as "com.apple.macbookpro-16-2021-silver".
    public static func matching(artwork: String?) -> Finish {
        guard let artwork else { return .silver }
        return all.first { artwork.hasSuffix("-" + $0.name) } ?? .silver
    }
}
