import Foundation
import FanControl
import WaftCore

/// Behaves like the fan firmware on the Macs people have documented.
package final class FakeSMC: SMCPort {
    /// Named after the first chip known to do it this way. Nobody has documented an M6 yet, so that one is the worst
    /// mixture of the others: the newer key, and a lock.
    package enum Generation: CaseIterable, Sendable {
        case m1, m3, m4, m5, m6
        /// Whether macOS only lets go of the fans once `Ftst` is set.
        var isLocked: Bool { [.m3, .m4, .m6].contains(self) }
        var hasNewKey: Bool { [.m5, .m6].contains(self) }
        /// The mode a fan is in while macOS decides.
        var automatic: Double { self == .m4 ? 3 : 0 }
    }

    package var values: [FourCC: Double] = [:]
    /// Real hardware accepts a write at once but reports the old value for a while.
    /// Measured on an M1 Max: up to 280 ms.
    package var latency: TimeInterval = 0.3
    private var clock: TimeInterval = 0
    private var pending: [(due: TimeInterval, key: FourCC, value: Double)] = []
    package private(set) var writes: [(FourCC, Double)] = []
    package let generation: Generation
    /// How many attempts macOS takes to let go after the unlock.
    package var attemptsUntilUnlocked = 40
    package var rejectsTargets = false
    /// How many times the firmware ignores being told to go back to automatic.
    package var ignoredReleases = 0
    /// Another app that takes a fan again as soon as someone gives it back.
    package var rival: (fan: Int, target: Double)?

    package var mode: (Int) -> FourCC { { [generation] in FanKeys(index: $0).modes[generation.hasNewKey ? 1 : 0] } }

    package init(_ generation: Generation = .m1, fans: Int = 2) {
        self.generation = generation
        values["FNum"] = Double(fans)
        for index in 0..<fans {
            let keys = FanKeys(index: index)
            values[keys.actual] = 1500
            values[keys.target] = 1500
            values[keys.minimum] = 1499
            values[keys.maximum] = 5348
            values[mode(index)] = generation.automatic
        }
        if generation.isLocked { values["Ftst"] = 0 }
    }

    package func read(_ key: FourCC) throws -> SMCValue {
        guard let value = values[key] else { throw SMCError.notFound }
        let isByte = key.description.lowercased().hasSuffix("md") || key == "Ftst" || key == "FNum"
        let empty = SMCValue(type: isByte ? "ui8 " : "flt ", bytes: isByte ? [0] : [0, 0, 0, 0])
        return empty.replacing(with: value)!
    }

    package func write(_ key: FourCC, _ value: SMCValue) throws {
        guard values[key] != nil else { throw SMCError.notFound }
        let number = value.number!
        writes.append((key, number))
        if rejectsTargets, key.description.hasSuffix("Tg") { throw SMCError.rejected(0x82) }
        if generation.isLocked, key.description.lowercased().hasSuffix("md"), number == 1 {
            guard values["Ftst"] == 1 else { throw SMCError.rejected(0x82) }
            attemptsUntilUnlocked -= 1
            guard attemptsUntilUnlocked < 0 else { throw SMCError.rejected(0x82) }
        }
        if number == 0, key.description.lowercased().hasSuffix("md"), ignoredReleases > 0 {
            ignoredReleases -= 1
            return
        }
        pending.append((clock + latency, key, number))
        if let rival, key == mode(rival.fan), number == 0 {
            pending.append((clock + latency, key, 1))
            pending.append((clock + latency, FanKeys(index: rival.fan).target, rival.target))
        }
        elapse(0)
    }

    package func elapse(_ seconds: TimeInterval) {
        clock += seconds
        while let next = pending.first, next.due <= clock + 0.0001 {
            values[next.key] = next.value
            pending.removeFirst()
        }
    }

    /// Real fans take a moment to get anywhere. While macOS decides, they go by the temperature.
    package func turn(_ seconds: TimeInterval, temperature: Double?) {
        for index in 0..<Int(values["FNum"] ?? 0) {
            let keys = FanKeys(index: index), slowest = values[keys.minimum]!, fastest = values[keys.maximum]!
            let own = slowest + (fastest - slowest) * (((temperature ?? 60) - 70) / 30).clamped(to: 0...1)
            let goal = isManual(index) ? target(index) : own, now = values[keys.actual]!
            values[keys.actual] = abs(goal - now) < 20 ? goal : now + (goal - now) * min(seconds / 4, 1)
        }
    }

    package func target(_ fan: Int) -> Double { values[FanKeys(index: fan).target]! }
    package func isManual(_ fan: Int) -> Bool { values[mode(fan)] == 1 }
}

package final class FakeMarker: ControlMarker {
    package var isSet = false
    package init() {}
}

/// A controller with a clock and a temperature the test sets by hand.
package final class Rig {
    package let smc: FakeSMC
    package let marker = FakeMarker()
    package var temperature: Double? = 60
    package var now: TimeInterval = 0
    package var waited: TimeInterval = 0
    package private(set) lazy var controller = FanController(
        smc: smc, marker: marker,
        hottest: { [unowned self] in temperature },
        pause: { [unowned self] in
            waited += $0
            now += $0
            smc.elapse($0)
        }
    )

    package init(_ smc: FakeSMC = FakeSMC()) { self.smc = smc }

    @discardableResult
    package func set(_ speeds: Double...) -> FanControlState {
        let state = controller.setSpeeds(speeds, now: now)
        smc.elapse(0.5)
        return state
    }

    package func advance(_ seconds: Int, keepingContact speeds: [Double]? = nil) {
        for _ in 0..<seconds {
            now += 1
            smc.elapse(1)
            if let speeds { controller.setSpeeds(speeds, now: now) }
            controller.tick(now: now)
        }
        smc.elapse(0.5)
    }
}
