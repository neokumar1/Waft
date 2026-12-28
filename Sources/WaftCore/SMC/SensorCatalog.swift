import Foundation

public enum SensorGroup: String, CaseIterable, Codable, Sendable, Identifiable {
    case cpu, gpu, memory, battery, storage, other
    public var id: Self { self }
}

public struct Sensor: Identifiable, Hashable, Sendable {
    public let key: FourCC
    public let name: String
    public let group: SensorGroup
    /// False for sensors Waft can read but has no reliable name for.
    public let isNamed: Bool
    public var id: FourCC { key }

    public init(key: FourCC, name: String, group: SensorGroup, isNamed: Bool = true) {
        self.key = key
        self.name = name
        self.group = group
        self.isNamed = isNamed
    }
}

/// Names for the temperature sensors in each Apple silicon generation.
///
/// Apple doesn't publish these. The CPU, GPU and memory tables are adapted from
/// Stats (MIT, © Serhiy Mytrovtsiy); see THIRD_PARTY.md. Keys that a given Mac
/// doesn't have are dropped when it is scanned, so one table covers every tier.
///
/// Not every chip has one sensor per core. An M4 has eight for its four performance
/// cores, and four for its six efficiency cores.
public enum SensorCatalog {
    /// Temperatures outside this range mean the sensor is absent or switched off.
    public static let plausible = 10.0...130.0

    struct Chip {
        var superCores: [String] = []
        var performance: [String] = []
        var efficiency: [String] = []
        var gpu: [String] = []
        var memory: [String] = []
    }

    static let chips: [Int: Chip] = [
        1: Chip(
            performance: ["Tp01", "Tp05", "Tp0D", "Tp0H", "Tp0L", "Tp0P", "Tp0X", "Tp0b"],
            efficiency: ["Tp09", "Tp0T"],
            gpu: ["Tg05", "Tg0D", "Tg0L", "Tg0T"],
            memory: ["Tm02", "Tm06", "Tm0A", "Tm0E"]
        ),
        2: Chip(
            performance: ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0X", "Tp0b", "Tp0f", "Tp0j"],
            efficiency: ["Tp1h", "Tp1t", "Tp1p", "Tp1l"],
            gpu: ["Tg0f", "Tg0j"]
        ),
        3: Chip(
            performance: ["Tf04", "Tf09", "Tf0A", "Tf0B", "Tf0D", "Tf0E", "Tf44", "Tf49", "Tf4A", "Tf4B", "Tf4D", "Tf4E"],
            efficiency: ["Te05", "Te0L", "Te0P", "Te0S"],
            gpu: ["Tf14", "Tf18", "Tf19", "Tf1A", "Tf24", "Tf28", "Tf29", "Tf2A"]
        ),
        4: Chip(
            performance: ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"],
            efficiency: ["Te05", "Te0S", "Te09", "Te0H"],
            gpu: ["Tg0G", "Tg0H", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k"],
            memory: ["Tm0p", "Tm1p", "Tm2p"]
        ),
        5: Chip(
            superCores: ["Tp00", "Tp04", "Tp08", "Tp0C", "Tp0G", "Tp0K"],
            performance: ["Tp0O", "Tp0R", "Tp0U", "Tp0X", "Tp0a", "Tp0d", "Tp0g", "Tp0j", "Tp0m", "Tp0p", "Tp0u", "Tp0y"],
            gpu: ["Tg0U", "Tg0X", "Tg0d", "Tg0g", "Tg0j", "Tg1Y", "Tg1c", "Tg1g"]
        ),
        6: Chip(
            superCores: ["Tp0j", "Tp0g", "Tp09", "Tp07"],
            performance: ["Tp0m", "Tp0L", "Tp0I", "Tp0d", "Tp0E", "Tp0G", "Tp0b", "Tp05"],
            efficiency: ["Te07", "Te08", "Te09", "Te0c", "Te0h", "Te0i"],
            gpu: ["Tg1e", "Tg0d", "Tg0c", "Tg0b", "Tg1c", "Tg1d", "Tg07", "Tg1f", "Tg09"]
        ),
    ]

    /// The MacBook Neo uses an A series chip.
    static let a18Pro = Chip(
        performance: ["Tp05", "Tp0D"],
        efficiency: ["Te05", "Te0S"],
        gpu: ["Tg05", "Tg0D", "Tg0L", "Tg0e"]
    )

    static func table(for chip: String) -> Chip? {
        if chip.hasPrefix("A18") { return a18Pro }
        return MacIdentity.generation(ofChip: chip).flatMap { chips[$0] }
    }

    static let common: [(String, String, SensorGroup)] = [
        ("TB0T", "Battery", .battery),
        ("TB1T", "Battery Cell 1", .battery),
        ("TB2T", "Battery Cell 2", .battery),
        ("TH0x", "SSD", .storage),
        ("TaLP", "Airflow Left", .other),
        ("TaRF", "Airflow Right", .other),
        ("TW0P", "Wireless", .other),
        ("Ts0P", "Trackpad", .other),
        ("TCHP", "Charger", .other),
    ]

    /// The sensors with a name.
    /// - Parameters:
    ///   - present: The keys this Mac has. Without them, everything that might exist on the chip.
    ///   - cores: How many cores of each kind the chip has, fastest first. Sensors are only named
    ///     after single cores if there's exactly one for each.
    public static func named(chip name: String, present: Set<FourCC>? = nil, cores: [Int] = []) -> [Sensor] {
        var sensors: [Sensor] = []
        func found(_ texts: [String]) -> [FourCC] { texts.compactMap { FourCC($0) }.filter { present?.contains($0) ?? true } }
        func add(_ keys: [FourCC], _ name: String, _ group: SensorGroup) {
            sensors += keys.enumerated().map { Sensor(key: $0.element, name: "\(name) \($0.offset + 1)", group: group) }
        }
        if let chip = table(for: name) {
            let kinds = [("Super", found(chip.superCores)), ("Performance", found(chip.performance)), ("Efficiency", found(chip.efficiency))]
            let isOneEach = kinds.map(\.1.count).filter { $0 > 0 } == cores
            for (kind, keys) in kinds { add(keys, isOneEach ? "\(kind) Core" : "\(kind) Core Sensor", .cpu) }
            add(found(chip.gpu), "GPU Sensor", .gpu)
            add(found(chip.memory), "Memory", .memory)
        }
        for (text, name, group) in common { sensors += found([text]).map { Sensor(key: $0, name: name, group: group) } }
        return sensors
    }

    /// Whether every CPU sensor is named after one core.
    public static func isOnePerCore(_ sensors: [Sensor]) -> Bool {
        sensors.allSatisfy { $0.group != .cpu || $0.isNamed && !$0.name.contains("Sensor") }
    }

    /// Sensors this Mac has. Named sensors come first, in catalogue order.
    ///
    /// Parts that are switched off read 0 until they wake up, so this includes sensors without
    /// a believable temperature. Without them, nobody would notice those parts getting hot later.
    public static func scan(_ smc: SMCConnection, chip: String, cores: [Int] = MacIdentity.coreCounts()) -> [Sensor] {
        let readings = smc.keys(startingWith: ["T"]).compactMap { key in smc.number(key).map { (key, $0) } }
        return resolve(present: readings.map(\.0), asleep: Set(readings.filter { !plausible.contains($0.1) }.map(\.0)), chip: chip, cores: cores)
    }

    static func resolve(present: [FourCC], asleep: Set<FourCC> = [], chip: String, cores: [Int] = []) -> [Sensor] {
        let sensors = named(chip: chip, present: Set(present), cores: cores)
        let known = Set(sensors.map(\.key)), unnamed = present.filter { !known.contains($0) }
        func starts(_ key: FourCC, with prefixes: [String]) -> Bool { prefixes.contains { key.description.hasPrefix($0) } }
        /// Whether the names for a part suit this chip. If only sensors without a name are awake, they don't.
        func isNamed(_ group: SensorGroup, _ prefixes: [String]) -> Bool {
            let keys = sensors.filter { $0.group == group }.map(\.key)
            return keys.contains { !asleep.contains($0) }
                || !keys.isEmpty && !unnamed.contains { !asleep.contains($0) && starts($0, with: prefixes) }
        }
        // On a chip newer than this table, core sensors still start with Tp, Te and Tg.
        // They drive fan safety, so group them even though their exact names are unknown.
        let cpu = isNamed(.cpu, ["Tp", "Te"]) ? [] : ["Tp", "Te"], gpu = isNamed(.gpu, ["Tg"]) ? [] : ["Tg"]
        return sensors + unnamed.map { key in
            let group: SensorGroup = starts(key, with: cpu) ? .cpu : starts(key, with: gpu) ? .gpu : .other
            return Sensor(key: key, name: key.description, group: group, isNamed: false)
        }
    }
}
