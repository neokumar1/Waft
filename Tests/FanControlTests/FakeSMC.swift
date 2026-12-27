import Foundation
@testable import FanControl
import WaftCore

/// Behaves like the fan firmware on the Macs people have documented.
final class FakeSMC: SMCPort {
    enum Generation { case m1, m4, m5 }

    var values: [FourCC: Double] = [:]
    private(set) var writes: [(FourCC, Double)] = []
    let generation: Generation
    /// How many attempts macOS takes to let go after the unlock.
    var attemptsUntilUnlocked = 40
    var rejectsTargets = false
    /// How many times the firmware ignores being told to go back to automatic.
    var ignoredReleases = 0

    var mode: (Int) -> FourCC { { [generation] in FanKeys(index: $0).modes[generation == .m5 ? 1 : 0] } }

    init(_ generation: Generation = .m1, fans: Int = 2) {
        self.generation = generation
        values["FNum"] = Double(fans)
        for index in 0..<fans {
            let keys = FanKeys(index: index)
            values[keys.actual] = 1500
            values[keys.target] = 1500
            values[keys.minimum] = 1499
            values[keys.maximum] = 5348
            values[mode(index)] = generation == .m4 ? 3 : 0
        }
        if generation == .m4 { values["Ftst"] = 0 }
    }

    func read(_ key: FourCC) throws -> SMCValue {
        guard let value = values[key] else { throw SMCError.notFound }
        let isByte = key.description.lowercased().hasSuffix("md") || key == "Ftst" || key == "FNum"
        let empty = SMCValue(type: isByte ? "ui8 " : "flt ", bytes: isByte ? [0] : [0, 0, 0, 0])
        return empty.replacing(with: value)!
    }

    func write(_ key: FourCC, _ value: SMCValue) throws {
        guard values[key] != nil else { throw SMCError.notFound }
        let number = value.number!
        writes.append((key, number))
        if rejectsTargets, key.description.hasSuffix("Tg") { throw SMCError.rejected(0x82) }
        if generation == .m4, key.description.hasSuffix("Md"), number == 1 {
            guard values["Ftst"] == 1 else { throw SMCError.rejected(0x82) }
            attemptsUntilUnlocked -= 1
            guard attemptsUntilUnlocked < 0 else { throw SMCError.rejected(0x82) }
        }
        if number == 0, key.description.lowercased().hasSuffix("md"), ignoredReleases > 0 {
            ignoredReleases -= 1
            return
        }
        values[key] = number
    }

    func target(_ fan: Int) -> Double { values[FanKeys(index: fan).target]! }
    func isManual(_ fan: Int) -> Bool { values[mode(fan)] == 1 }
}

final class FakeMarker: ControlMarker { var isSet = false }

/// A controller with a clock and a temperature the test sets by hand.
final class Rig {
    let smc: FakeSMC
    let marker = FakeMarker()
    var temperature: Double? = 60
    var now = Date(timeIntervalSinceReferenceDate: 0)
    var waited: TimeInterval = 0
    private(set) lazy var controller = FanController(
        smc: smc, marker: marker,
        hottest: { [unowned self] in temperature },
        pause: { [unowned self] in waited += $0 }
    )

    init(_ smc: FakeSMC = FakeSMC()) { self.smc = smc }

    @discardableResult
    func set(_ speeds: Double...) -> FanControlState { controller.setSpeeds(speeds, now: now) }

    func advance(_ seconds: Int, keepingContact speeds: [Double]? = nil) {
        for _ in 0..<seconds {
            now.addTimeInterval(1)
            if let speeds { controller.setSpeeds(speeds, now: now) }
            controller.tick(now: now)
        }
    }
}
