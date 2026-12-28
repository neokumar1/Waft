import Observation
import WaftCore

/// Keeps every part's details ready while one of Waft's windows is open, so a card is
/// full the moment it appears.
@MainActor @Observable
final class ComponentDetails {
    private(set) var stats: [SensorGroup: ComponentStats] = [:]
    /// The "Maximum Capacity" shown in System Settings.
    private(set) var batteryHealth: String?
    /// The part whose card is open. It's read at once and then every second, the others every five.
    @ObservationIgnored var open: SensorGroup? { didSet { if open != nil, open != oldValue { pause?.cancel() } } }

    @ObservationIgnored private let reader = ComponentReader()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var pause: Task<Void, Never>?
    @ObservationIgnored private var readAt: [SensorGroup: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var healthReadAt: ContinuousClock.Instant?

    func start() {
        guard loop == nil else { return }
        loop = Task {
            await reader.reset()
            // Load and speed compare two readings, so the second one follows as soon as it can.
            await read(SensorGroup.detailed)
            if stats[.battery] != nil { readHealth() }
            var everythingReadAt = ContinuousClock.now
            await read(SensorGroup.detailed)
            while !Task.isCancelled {
                await rest(open == nil ? .seconds(5) : .seconds(1))
                if .now - everythingReadAt > .seconds(4.5) {
                    everythingReadAt = .now
                    await read(SensorGroup.detailed)
                } else if let open {
                    await read([open])
                }
            }
        }
    }

    private func read(_ groups: [SensorGroup]) async {
        for group in groups {
            // Load is counted in hundredths of a second, so two readings have to be a little apart.
            if let last = readAt[group] { try? await Task.sleep(until: last + .milliseconds(150)) }
            let next = await reader.read(group)
            readAt[group] = .now
            guard !Task.isCancelled else { return }
            if let next, next != stats[group] { stats[group] = next }
        }
    }

    /// Until the time is up, a card opens or nobody's looking anymore.
    private func rest(_ time: Duration) async {
        guard !Task.isCancelled else { return }
        let sleep = Task { _ = try? await Task.sleep(for: time, tolerance: .milliseconds(20)) }
        pause = sleep
        await sleep.value
    }

    func stop() {
        loop?.cancel()
        pause?.cancel()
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
