import Foundation

/// Temperature to fan speed, as a fraction between a fan's slowest and fastest speed.
public struct FanCurve: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable, Identifiable {
        public var id: Int
        public var temperature: Double
        public var speed: Double

        public init(id: Int, temperature: Double, speed: Double) {
            self.id = id
            self.temperature = temperature
            self.speed = speed
        }
    }

    public static let temperatures = 30.0...95.0
    static let gap = 3.0

    public private(set) var points: [Point]

    /// Quiet at everyday temperatures, full speed before macOS starts to slow the chip.
    public static let standard = FanCurve(points: [
        Point(id: 0, temperature: 50, speed: 0),
        Point(id: 1, temperature: 70, speed: 0.35),
        Point(id: 2, temperature: 88, speed: 1),
    ])

    init(points: [Point]) { self.points = points }

    public func speed(at temperature: Double) -> Double {
        guard let first = points.first, let last = points.last else { return 1 }
        if temperature <= first.temperature { return first.speed }
        if temperature >= last.temperature { return last.speed }
        for (low, high) in zip(points, points.dropFirst()) where temperature <= high.temperature {
            let progress = (temperature - low.temperature) / (high.temperature - low.temperature)
            return low.speed + (high.speed - low.speed) * progress
        }
        return last.speed
    }

    /// Moves a point, keeping the curve rising from left to right.
    public mutating func move(_ id: Int, temperature: Double, speed: Double) {
        guard let index = points.firstIndex(where: { $0.id == id }) else { return }
        let lower = index > 0 ? points[index - 1] : nil
        let upper = index < points.count - 1 ? points[index + 1] : nil
        let temperatureRange = (lower.map { $0.temperature + Self.gap } ?? Self.temperatures.lowerBound)
            ... (upper.map { $0.temperature - Self.gap } ?? Self.temperatures.upperBound)
        let speedRange = (lower?.speed ?? 0)...(upper?.speed ?? 1)
        points[index].temperature = temperature.clamped(to: temperatureRange)
        points[index].speed = speed.clamped(to: speedRange)
    }
}

/// Speeds up within seconds and slows down over about a minute, so fans never hunt.
public struct FanSmoother: Sendable {
    static let riseTime = 4.0
    static let fallTime = 25.0
    public private(set) var level: Double?

    /// - Parameter level: Where the fans are already, if this carries on for another copy of Waft.
    public init(level: Double? = nil) { self.level = level }

    public mutating func update(target: Double, elapsed: TimeInterval) -> Double {
        guard let current = level else {
            level = target
            return target
        }
        let time = target > current ? Self.riseTime : Self.fallTime
        let next = current + (target - current) * (1 - exp(-max(0, elapsed) / time))
        level = abs(next - target) < 0.005 ? target : next
        return level ?? target
    }

    public mutating func reset() { level = nil }
}

/// The speed to show for a fan. Even at a steady pace a real one reads a few turns more or less every
/// time, and numbers that never rest are distracting and cost power.
public struct SteadySpeed: Equatable, Sendable {
    /// In steps of 10. Never more than 15 away from the last reading.
    public private(set) var rpm = 0.0

    public init() {}

    public mutating func update(_ reading: Double) {
        guard abs(reading - rpm) >= 15 || (reading < 1) != (rpm < 1) else { return }
        rpm = reading < 1 ? 0 : max((reading / 10).rounded() * 10, 10)
    }
}

extension Comparable {
    public func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
