import SwiftUI

/// One colour scale for heat, used by the 3D parts and the readings beside them.
/// Always shown together with a number, never on its own.
public enum Thermal {
    static let stops: [(temperature: Double, color: SIMD3<Double>)] = [
        (25, [0.25, 0.55, 0.92]),
        (45, [0.30, 0.72, 0.78]),
        (54, [0.72, 0.78, 0.45]),
        (64, [0.96, 0.74, 0.30]),
        (80, [0.95, 0.47, 0.22]),
        (98, [0.88, 0.18, 0.20]),
    ]

    static func rgb(_ temperature: Double) -> SIMD3<Double> {
        guard let first = stops.first, let last = stops.last else { return .zero }
        if temperature <= first.temperature { return first.color }
        for (low, high) in zip(stops, stops.dropFirst()) where temperature <= high.temperature {
            let t = (temperature - low.temperature) / (high.temperature - low.temperature)
            return low.color + (high.color - low.color) * t
        }
        return last.color
    }

    /// Air leaving the Mac is always warmer than the room, so it starts at amber.
    static func warmAir(_ temperature: Double) -> SIMD3<Double> {
        let t = min(max((temperature - 34) / 44, 0), 1)
        return SIMD3(0.95, 0.70, 0.36) + (SIMD3(0.90, 0.28, 0.18) - SIMD3(0.95, 0.70, 0.36)) * t
    }

    public static func color(_ temperature: Double) -> Color {
        let c = rgb(temperature)
        return Color(.sRGB, red: c.x, green: c.y, blue: c.z)
    }
}
