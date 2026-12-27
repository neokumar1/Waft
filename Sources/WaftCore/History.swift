import Foundation

public struct Sample: Equatable, Sendable {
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
        samples.append(sample)
        let cutoff = sample.date.addingTimeInterval(-Self.duration)
        // Trim in batches, so appending stays cheap.
        if let first = samples.first, first.date < cutoff.addingTimeInterval(-60) {
            samples.removeAll { $0.date < cutoff }
        }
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
