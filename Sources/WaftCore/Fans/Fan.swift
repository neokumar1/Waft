import Foundation

/// The SMC keys for one fan.
public struct FanKeys: Sendable {
    public let index: Int
    public var actual: FourCC { key("Ac") }
    public var target: FourCC { key("Tg") }
    public var minimum: FourCC { key("Mn") }
    public var maximum: FourCC { key("Mx") }
    /// The mode key is F0Md on most Macs and F0md on newer ones.
    public var modes: [FourCC] { [key("Md"), key("md")] }

    public init(index: Int) { self.index = index }

    private func key(_ suffix: String) -> FourCC { FourCC("F\(index)\(suffix)") ?? "F0Ac" }
}

public struct Fan: Identifiable, Equatable, Sendable {
    public let id: Int
    public var rpm: Double
    public var minimum: Double
    public var maximum: Double

    public init(id: Int, rpm: Double, minimum: Double, maximum: Double) {
        self.id = id
        self.rpm = rpm
        self.minimum = minimum
        self.maximum = maximum
    }

    /// Where the fan is between its slowest and fastest speed.
    public var level: Double {
        maximum > minimum ? ((rpm - minimum) / (maximum - minimum)).clamped(to: 0...1) : 0
    }

    public func rpm(atLevel level: Double) -> Double {
        minimum + (maximum - minimum) * level.clamped(to: 0...1)
    }

    public static func readAll(_ smc: SMCPort) -> [Fan] {
        let count = Int((smc.number("FNum") ?? 0).clamped(to: 0...9))
        return (0..<count).compactMap { index in
            let keys = FanKeys(index: index)
            // No fan in a Mac turns faster than 20,000 rpm, so more is a misreading, and maybe one too large to show.
            // As long as its limits make sense, it can still be controlled.
            guard let rpm = smc.number(keys.actual), let maximum = smc.number(keys.maximum), maximum > 0, maximum <= 20_000 else { return nil }
            return Fan(id: index, rpm: rpm.clamped(to: 0...20_000), minimum: (smc.number(keys.minimum) ?? 0).clamped(to: 0...maximum), maximum: maximum)
        }
    }
}
