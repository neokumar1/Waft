import Foundation
import WaftCore

struct Snapshot: Sendable {
    var temperatures: [FourCC: Double] = [:]
    var fans: [Fan] = []
    var watts: Double?
}

/// Reads the hardware away from the main thread.
actor SensorReader {
    private let smc = try? SMCConnection()

    func identify() -> (mac: MacIdentity, sensors: [Sensor]) {
        let mac = MacIdentity.current(smc: smc)
        return (mac, smc.map { SensorCatalog.scan($0, chip: mac.chip) } ?? [])
    }

    /// Fan speeds alone, for following a change closely.
    func readFans() -> [Fan] { smc.map(Fan.readAll) ?? [] }

    func read(_ keys: [FourCC]) -> Snapshot {
        guard let smc else { return Snapshot() }
        var snapshot = Snapshot()
        for key in keys {
            guard let value = smc.number(key), SensorCatalog.plausible.contains(value) else { continue }
            snapshot.temperatures[key] = value
        }
        snapshot.fans = Fan.readAll(smc)
        snapshot.watts = smc.number("PSTR").flatMap { (0.1...2000).contains($0) ? $0 : nil }
        return snapshot
    }
}
