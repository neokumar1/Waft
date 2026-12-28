import Foundation

/// What a change of fan speed did to the temperature.
public struct FanGain: Equatable, Sendable {
    /// Degrees Celsius. Below zero if it got warmer.
    public var cooler: Double
    /// Revolutions per minute. Below zero if the fans slowed down.
    public var faster: Double

    public init(cooler: Double, faster: Double) {
        self.cooler = cooler
        self.faster = faster
    }
}

/// What there is to say about a change of fan speed.
public enum FanOutcome: Equatable, Sendable {
    /// It's too early to tell. The share of the wait that's over, and 1 while the Mac still hasn't had a quiet minute.
    case comparing(Double)
    case gain(FanGain)
    /// The temperature differs by no more than it does anyway. The fans are this much faster or, below zero, slower.
    case same(faster: Double)
    /// The Mac had more to do than before.
    case busier
    /// Something else made the difference, such as less work or the sun.
    case unclear

    /// Whether this is the last word.
    public var isResult: Bool {
        switch self {
        case .gain, .same: true
        case .comparing, .busier, .unclear: false
        }
    }
}

/// A change of fan speed that someone made. Later it shows what they got for it.
public struct FanChange: Codable, Equatable, Sendable {
    /// Fans take up to 14 seconds to get there, and a Mac about a minute and a half to settle.
    static let settling: TimeInterval = 105
    /// How long before and after are, to even out what else the Mac was doing.
    static let window: TimeInterval = 60
    /// How long it's worth telling, or waiting for a quiet minute.
    static let life: TimeInterval = 600
    /// How different the Mac's power use may be in the two minutes.
    static let fairShare = 0.1
    /// In degrees. With its fans untouched, a working Mac's temperature differed by less than this in 92 of 100 comparisons
    /// that were fair by the rule above.
    static let clear = 4.0

    private var started: Date
    private var ended: Date

    /// Changes in quick succession count as one, such as those from dragging a slider: until the Mac
    /// has settled, there's nothing new to compare with.
    public init(at date: Date, after last: FanChange? = nil) {
        let isNew = last.map { date.timeIntervalSince($0.ended) > Self.settling + Self.window } ?? true
        started = isNew ? date : last!.started
        ended = date
    }

    public func isOver(at date: Date) -> Bool { date.timeIntervalSince(ended) > Self.life }

    /// Compares the minute before the change with the latest one. Nil if there's nothing to compare: the fans run
    /// about as fast as before, or nobody knows how things were then.
    public func outcome(in samples: [Sample]) -> FanOutcome? {
        guard let last = samples.last, let speed = last.speed, let before = Minute(samples, until: started), abs(speed - before.rpm) >= 500 else { return nil }
        let wait = Self.settling + Self.window, passed = last.date.timeIntervalSince(ended)
        guard passed >= wait, let after = Minute(samples, until: last.date) else { return .comparing(min(max(passed / wait, 0), 1)) }
        guard abs(before.watts - after.watts) <= Self.fairShare * max(before.watts, after.watts) else { return after.watts > before.watts ? .busier : .unclear }
        let gain = FanGain(cooler: before.temperature - after.temperature, faster: after.rpm - before.rpm)
        if abs(gain.cooler) < Self.clear { return .same(faster: gain.faster) }
        // Faster fans can't warm a Mac up. If it looks like that, something else did.
        return (gain.cooler > 0) == (gain.faster > 0) ? .gain(gain) : .unclear
    }

    /// The averages of a minute in which nothing much changed.
    private struct Minute {
        var temperature = 0.0, rpm = 0.0, watts = 0.0

        init?(_ samples: [Sample], until end: Date) {
            let start = end.addingTimeInterval(-window)
            let all = samples.filter { $0.date >= start && $0.date <= end }
            // The Mac may have been asleep for part of it.
            guard all.count >= 8, let first = all.first, let last = all.last, last.date.timeIntervalSince(first.date) > window * 0.75 else { return nil }
            let temperatures = all.compactMap { [$0.cpu, $0.gpu].compactMap(\.self).max() }, powers = all.compactMap(\.watts)
            let speeds = all.compactMap(\.speed)
            guard temperatures.count == all.count, powers.count == all.count, speeds.count == all.count else { return nil }
            func mean(_ values: some Collection<Double>) -> Double { values.reduce(0, +) / Double(values.count) }
            let half = temperatures.count / 2
            guard abs(mean(temperatures.prefix(half)) - mean(temperatures.suffix(half))) < 3, speeds.max()! - speeds.min()! < 400 else { return nil }
            (temperature, rpm, watts) = (mean(temperatures), mean(speeds), mean(powers))
        }
    }
}

private extension Sample {
    /// All fans together, because it's the air of all of them that cools the Mac.
    var speed: Double? { fanRPM.isEmpty ? nil : fanRPM.reduce(0, +) / Double(fanRPM.count) }
}
