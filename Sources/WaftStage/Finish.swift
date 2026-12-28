import AppKit

/// Enclosure colour, named after the CoreTypes artwork for the Mac's exact finish.
public struct Finish: Sendable, Equatable {
    public var name: String
    public var red: Double, green: Double, blue: Double
    public var isDark: Bool { (red + green + blue) / 3 < 0.35 }

    /// The front of an iMac is a paler shade than its back.
    var pale: SIMD3<Double> {
        switch name {
        case "2021-yellow", "2023-yellow": [0.97, 0.84, 0.58]
        case "yellow": [0.96, 0.91, 0.72]
        case "green": [0.71, 0.83, 0.75]
        case "blue": [0.70, 0.78, 0.88]
        case "pink": [0.97, 0.78, 0.83]
        case "red": [0.96, 0.80, 0.77]
        case "purple": [0.78, 0.77, 0.90]
        case "orange": [0.93, 0.72, 0.62]
        default: [0.83, 0.835, 0.84]
        }
    }

    /// The same colour, mixed with white. A MacBook Neo's keys are a pale shade of its case.
    func whitened(_ share: Double) -> SIMD3<Double> { SIMD3(red, green, blue) * (1 - share) + 0.86 * share }

    public static let silver = Finish(name: "silver", red: 0.78, green: 0.785, blue: 0.79)

    /// Longest names first, so "space-black" wins over "black".
    static let all: [Finish] = [
        Finish(name: "space-black", red: 0.205, green: 0.20, blue: 0.21),
        Finish(name: "space-gray", red: 0.545, green: 0.555, blue: 0.585),
        Finish(name: "rose-gold", red: 0.80, green: 0.62, blue: 0.58),
        Finish(name: "starlight", red: 0.80, green: 0.765, blue: 0.70),
        Finish(name: "stardust", red: 0.80, green: 0.765, blue: 0.70),
        Finish(name: "midnight", red: 0.16, green: 0.19, blue: 0.245),
        Finish(name: "sky-blue", red: 0.67, green: 0.74, blue: 0.80),
        Finish(name: "indigo", red: 0.275, green: 0.32, blue: 0.455),
        Finish(name: "citrus", red: 0.85, green: 0.83, blue: 0.48),
        Finish(name: "blush", red: 0.86, green: 0.73, blue: 0.725),
        Finish(name: "silver", red: 0.78, green: 0.785, blue: 0.79),
        // The first two coloured iMacs were a deeper yellow than the one from 2024.
        Finish(name: "2021-yellow", red: 0.90, green: 0.68, blue: 0.24),
        Finish(name: "2023-yellow", red: 0.90, green: 0.68, blue: 0.24),
        Finish(name: "yellow", red: 0.88, green: 0.70, blue: 0.30),
        Finish(name: "orange", red: 0.86, green: 0.45, blue: 0.30),
        Finish(name: "purple", red: 0.50, green: 0.48, blue: 0.72),
        Finish(name: "green", red: 0.30, green: 0.55, blue: 0.47),
        Finish(name: "pink", red: 0.84, green: 0.42, blue: 0.44),
        Finish(name: "blue", red: 0.28, green: 0.47, blue: 0.66),
        Finish(name: "gold", red: 0.83, green: 0.69, blue: 0.63),
        Finish(name: "red", red: 0.84, green: 0.42, blue: 0.44),
    ]

    /// - Parameter artwork: A CoreTypes identifier such as "com.apple.macbookpro-16-2021-silver".
    public static func matching(artwork: String?) -> Finish { artwork.flatMap(named) ?? .silver }

    /// The colour is usually the last word, but some names carry the year after it, such as
    /// "macbookpro-13-retina-touchid-space-gray-late-2020".
    static func named(in artwork: String) -> Finish? {
        let words = "-" + artwork + "-"
        return all.first { words.contains("-" + $0.name + "-") }
    }
}
