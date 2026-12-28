import Foundation

/// How Waft hands moving fans back to macOS.
///
/// Letting go of a fast fan makes macOS stop it dead, and a fan that has just stopped
/// won't start again for up to 11 seconds. So slow down first, then stay at the quietest
/// speed for a moment in case the person changes their mind.
public struct WindDown: Equatable, Sendable {
    static let slowing: TimeInterval = 3
    static let waiting: TimeInterval = 10
    /// Above this the Mac needs its fans, so macOS should have them straight away.
    public static let hot = 85.0

    private let start: [Double]

    /// - Parameter levels: How fast each fan is now, from 0 (slowest) to 1 (fastest).
    public init(from levels: [Double]) { start = levels.map { $0.clamped(to: 0...1) } }

    /// The level for each fan, or nil when it's time to let go.
    public func levels(after elapsed: TimeInterval, temperature: Double?) -> [Double]? {
        guard elapsed < Self.slowing + Self.waiting, let temperature, temperature < Self.hot else { return nil }
        let t = (elapsed / Self.slowing).clamped(to: 0...1)
        let remaining = (1 - t) * (1 - t)
        return start.map { $0 * remaining }
    }
}

/// Runs one piece of work at a time. Calls that arrive while it's busy make it run once
/// more afterwards, so the newest request always gets through and none pile up.
@MainActor
public final class LatestOnly {
    public private(set) var isRunning = false
    private var isWanted = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func run(_ work: @MainActor () async -> Void) async {
        isWanted = true
        guard !isRunning else { return }
        isRunning = true
        while isWanted {
            isWanted = false
            await work()
        }
        isRunning = false
        waiting.forEach { $0.resume() }
        waiting = []
    }

    /// Comes back once nothing is running any more.
    public func finish() async {
        if isRunning { await withCheckedContinuation { waiting.append($0) } }
    }
}

/// The marked speeds in Manual, and how strongly the slider catches on them.
public enum FanNotch {
    public static let levels: [Double] = [0, 0.25, 0.5, 0.75, 1]
    static let reach = 0.025

    public static func snapped(_ level: Double) -> Double {
        levels.first { abs($0 - level) <= reach } ?? level.clamped(to: 0...1)
    }

    public static func isOn(_ level: Double) -> Bool { levels.contains { abs($0 - level) < 0.001 } }

    /// The next notch up or down, for the keyboard and VoiceOver.
    public static func next(from level: Double, up: Bool) -> Double {
        up ? levels.first { $0 > level + 0.001 } ?? 1 : levels.last { $0 < level - 0.001 } ?? 0
    }
}
