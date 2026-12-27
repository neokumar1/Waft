import Observation
import WaftCore

/// Keeps every part's details ready while one of Waft's windows is open, so a card is
/// full the moment it appears.
@MainActor @Observable
final class ComponentDetails {
    private(set) var stats: [SensorGroup: ComponentStats] = [:]
    /// The "Maximum Capacity" shown in System Settings.
    private(set) var batteryHealth: String?
    /// The part whose card is open. Everything about it is refreshed every second.
    @ObservationIgnored var open: SensorGroup?

    @ObservationIgnored private let reader = ComponentReader()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var healthReadAt: ContinuousClock.Instant?

    func start() {
        guard loop == nil else { return }
        loop = Task {
            await reader.reset()
            var round = 0
            while !Task.isCancelled {
                for group in SensorGroup.detailed {
                    let next = await reader.read(group, thoroughly: round < 2 || round.isMultiple(of: 5) || group == open)
                    guard !Task.isCancelled else { return }
                    if let next, next != stats[group] { stats[group] = next }
                }
                if round == 0, stats[.battery] != nil { readHealth() }
                round += 1
                // Load and speed compare two readings, so the second one follows quickly.
                try? await Task.sleep(for: round == 1 ? .milliseconds(150) : .seconds(1), tolerance: .milliseconds(20))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        stats = [:]
    }

    /// Takes a fifth of a second and changes about once a month, so once a day is plenty.
    private func readHealth() {
        guard healthReadAt.map({ .now - $0 > .seconds(86_400) }) ?? true else { return }
        healthReadAt = .now
        Task { batteryHealth = await ComponentReader.batteryHealth() ?? batteryHealth }
    }
}
