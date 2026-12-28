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

/// A change of fan speed that someone made. Later it shows what they got for it.
public struct FanChange: Codable, Equatable, Sendable {
    /// Fans take up to 14 seconds to get there, and a Mac about a minute and a half to settle.
    static let settling: TimeInterval = 105
    /// How long before and after are, to even out what else the Mac was doing.
    static let window: TimeInterval = 60
    /// How long it's worth telling, or waiting for a quiet minute.
    static let life: TimeInterval = 600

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

    /// Compares the minute before the change with the latest one. Nothing if that wouldn't be fair, because the Mac
    /// was busier in one of them or something was still changing, or if it made no real difference.
    public func gain(in samples: [Sample]) -> FanGain? {
        guard let now = samples.last?.date, now.timeIntervalSince(ended) >= Self.settling + Self.window,
              let before = Minute(samples, until: started), let after = Minute(samples, until: now),
              abs(before.watts - after.watts) <= 0.15 * max(before.watts, after.watts) else { return nil }
        let gain = FanGain(cooler: before.temperature - after.temperature, faster: after.rpm - before.rpm)
        // Faster fans can't warm a Mac up. If it looks like that, something else did, such as the sun.
        guard abs(gain.faster) >= 500, abs(gain.cooler) >= 2, (gain.cooler > 0) == (gain.faster > 0) else { return nil }
        return gain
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
            let speeds = all.compactMap { $0.fanRPM.isEmpty ? nil : $0.fanRPM.reduce(0, +) / Double($0.fanRPM.count) }
            guard temperatures.count == all.count, powers.count == all.count, speeds.count == all.count else { return nil }
            func mean(_ values: some Collection<Double>) -> Double { values.reduce(0, +) / Double(values.count) }
            let half = temperatures.count / 2
            guard abs(mean(temperatures.prefix(half)) - mean(temperatures.suffix(half))) < 3, speeds.max()! - speeds.min()! < 400 else { return nil }
            (temperature, rpm, watts) = (mean(temperatures), mean(speeds), mean(powers))
        }
    }
}
