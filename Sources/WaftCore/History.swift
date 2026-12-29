import Foundation

public struct Sample: Codable, Equatable, Sendable {
    public var date: Date
    public var cpu: Double?
    public var gpu: Double?
    public var fanRPM: [Double]
    public var watts: Double?

    public init(date: Date, cpu: Double?, gpu: Double?, fanRPM: [Double], watts: Double?) {
        self.date = date
        self.cpu = cpu
        self.gpu = gpu
        self.fanRPM = fanRPM
        self.watts = watts
    }
}

/// The last hour, kept in memory only.
public struct History: Sendable {
    public static let duration: TimeInterval = 3600
    public private(set) var samples: [Sample] = []

    public init() {}

    public mutating func append(_ sample: Sample) {
        // After the clock was set back, what came later would never get old enough to go.
        if let last = samples.last, last.date > sample.date { samples.removeAll { $0.date > sample.date } }
        samples.append(sample)
        let cutoff = sample.date.addingTimeInterval(-Self.duration)
        // Trim in batches, so appending stays cheap.
        if let first = samples.first, first.date < cutoff.addingTimeInterval(-60) {
            samples.removeAll { $0.date < cutoff }
        }
    }

    /// About 180 of them: the hottest of every few seconds, 20 once there's a full hour, and the latest.
    /// The slots stay where they are as time goes on, so a chart of these never shimmers, and no spike
    /// goes missing.
    public var thinned: [Sample] {
        guard let first = samples.first, let latest = samples.last else { return [] }
        // There can be a minute more than an hour. See append.
        let needed = min(latest.date.timeIntervalSince(first.date), Self.duration) / 180, length = [1.0, 2, 5, 10, 20].first { $0 >= needed } ?? 20
        var kept: [Sample] = [], slot = -Double.infinity
        for sample in samples {
            let next = (sample.date.timeIntervalSinceReferenceDate / length).rounded(.down)
            if next != slot {
                kept.append(sample)
                slot = next
            } else if let last = kept.last, sample.hottest > last.hottest {
                kept[kept.count - 1] = sample
            }
        }
        if let last = kept.last, latest.date > last.date { kept.append(latest) }
        return kept
    }

    public var csv: String {
        let fans = samples.map(\.fanRPM.count).max() ?? 0
        let header = ["Time", "CPU °C", "GPU °C"] + (0..<fans).map { "Fan \($0 + 1) rpm" } + ["Power W"]
        let formatter = ISO8601DateFormatter()
        func text(_ value: Double?, _ digits: Int) -> String {
            value.map { String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? ""
        }
        let rows = samples.map { sample in
            let speeds = (0..<fans).map { text($0 < sample.fanRPM.count ? sample.fanRPM[$0] : nil, 0) }
            return ([formatter.string(from: sample.date), text(sample.cpu, 1), text(sample.gpu, 1)] + speeds + [text(sample.watts, 1)])
                .joined(separator: ",")
        }
        return ([header.joined(separator: ",")] + rows).joined(separator: "\n") + "\n"
    }
}

extension Sample {
    var hottest: Double { max(cpu ?? 0, gpu ?? 0) }
}

/// The part of a scale worth showing, with round numbers to mark on it.
public struct ChartScale: Equatable, Sendable {
    public let range: ClosedRange<Double>
    public let marks: [Double]

    /// Covers at least ten degrees, so that a steady temperature looks steady. Nil without values.
    public init?(_ values: [Double]) {
        guard var low = values.min(), var high = values.max() else { return nil }
        if high - low < 10 { (low, high) = ((low + high) / 2 - 5, (low + high) / 2 + 5) }
        let step = [5.0, 10, 20, 50].first { (high / $0).rounded(.up) - (low / $0).rounded(.down) <= 4 } ?? 100
        let first = (low / step).rounded(.down) * step, last = (high / step).rounded(.up) * step
        range = first...last
        marks = Array(stride(from: first, through: last, by: step))
    }

    /// Where a value is, from 0 at the bottom to 1 at the top.
    public func share(of value: Double) -> Double { (value - range.lowerBound) / (range.upperBound - range.lowerBound) }
}
