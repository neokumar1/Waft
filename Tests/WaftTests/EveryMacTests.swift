import Foundation
import PretendHardware
import Testing
import WaftStage
@testable import Waft
@testable import WaftCore

/// A Mac nobody here owns: its sensors, its fan firmware and the helper's real rules for it, all in memory.
private actor PretendMac: HardwareReader, FanHelper {
    let identity: MacIdentity
    let sensors: [Sensor]
    private let rig: Rig
    private var temperature: Double?
    private(set) var updates = 0

    init(_ identity: MacIdentity, keys: [String], firmware: FakeSMC.Generation, temperature: Double? = 45) {
        self.identity = identity
        sensors = SensorCatalog.resolve(present: keys.compactMap { FourCC($0) }, chip: identity.chip)
        self.temperature = temperature
        let smc = FakeSMC(firmware, fans: identity.fanCount)
        // No two fans are alike.
        for fan in 0..<identity.fanCount { smc.values[FanKeys(index: fan).maximum] = 5000 + Double(fan) * 300 }
        rig = Rig(smc)
        rig.temperature = temperature
    }

    func pass(_ seconds: Int) {
        for _ in 0..<seconds {
            rig.advance(1)
            rig.smc.turn(1, temperature: temperature)
        }
    }
    func warm(to degrees: Double?) { (temperature, rig.temperature) = (degrees, degrees) }
    func fallAsleep() { rig.controller.systemWillSleep() }
    func wakeUp() { rig.controller.systemDidWake() }

    private var isWithMacOS: Bool { (0..<identity.fanCount).allSatisfy { !rig.smc.isManual($0) } && !rig.marker.isSet && !rig.controller.isControlling }
    /// How fast each fan was told to turn, from 0 (slowest) to 1 (fastest).
    private var levels: [Double] { readFans().map { ($0.id, $0) }.map { index, fan in (rig.smc.target(index) - fan.minimum) / (fan.maximum - fan.minimum) } }
    /// The fans' side of it: whether macOS has them, how fast they should turn, and whether anyone ever touched them.
    var look: (isWithMacOS: Bool, levels: [Double], isTouched: Bool) { (isWithMacOS, levels, !rig.smc.writes.isEmpty) }

    func identify() -> (mac: MacIdentity, sensors: [Sensor]) { (identity, sensors) }
    func readFans() -> [Fan] { Fan.readAll(rig.smc) }
    func read(_ keys: [FourCC]) -> Snapshot {
        Snapshot(temperatures: temperature.map { degrees in Dictionary(uniqueKeysWithValues: keys.map { ($0, degrees) }) } ?? [:], fans: readFans(), watts: 20)
    }
    func setSpeeds(_ rpm: [Double]) -> FanControlState? {
        let state = rig.controller.setSpeeds(rpm, now: rig.now)
        rig.smc.elapse(0.5)
        return state
    }
    func release() { rig.controller.release() }
    func wake() {}
    func disconnect() { if rig.controller.isControlling { rig.controller.release() } }
    func update(to program: Data) -> Bool { false }
}

/// Fan control is confirmed on two real Macs. For every other one, this is the next best thing: each model goes
/// through a day with the app's own code, from its name to the last sentence on screen.
@MainActor @Suite struct EveryMac {
    struct Machine: CustomTestStringConvertible {
        var model: String, chip: String, fans: Int
        var testDescription: String { "\(model), \(chip)" }
    }

    /// The number before the comma counts Apple's generations. Every tier of a chip shares one table of sensors.
    nonisolated static let machines: [Machine] = MacBodies.all.flatMap(\.models).sorted().map { model in
        let chip = switch model.prefix(while: { $0 != "," }) {
        case "MacBookAir10", "MacBookPro17", "Macmini9", "iMac21": "M1"
        case "MacBookPro18": "M1 Pro"
        case "Mac13": "M1 Max"
        case "Mac14": "M2"
        case "Mac15": "M3"
        case "Mac16": "M4"
        case "Mac17": model == "Mac17,5" ? "A18 Pro" : "M5"
        case "Mac18": "M6"
        default: "?"
        }
        return Machine(model: model, chip: chip, fans: MacBodies.body(model: model, marketingName: "")?.fanCount ?? -1)
    }

    /// One of these Macs with Waft on it.
    @MainActor private final class Desk {
        let mac: PretendMac, model: AppModel
        private let settings: TemporarySettings
        private var now = ContinuousClock.now
        /// Everything Waft said about the fans.
        private(set) var said: [String] = []

        init(_ mac: PretendMac) async throws {
            self.mac = mac
            settings = try TemporarySettings()
            let preferences = Preferences(defaults: settings.defaults), identity = mac.identity
            (preferences.acceptedModel, preferences.invitedModel, preferences.isWelcomed, preferences.usesFahrenheit) = (identity.modelIdentifier, identity.modelIdentifier, true, false)
            model = AppModel(preferences: preferences, mac: identity, body: MacBodies.body(model: identity.modelIdentifier, marketingName: identity.marketingName),
                             sensors: mac.sensors, reader: mac, client: mac, helper: HelperInstaller(state: .installed))
            model.clock = { [unowned self] in now }
            await model.tick()
        }

        /// Two seconds at a time, as Waft reads.
        func wait(_ seconds: Int) async {
            for _ in 0..<seconds / 2 {
                now += .seconds(2)
                await mac.pass(2)
                await model.tick()
                if model.hasFans { said.append(FanStatusText.sentence(for: model)) }
            }
        }

        func close() async {
            await model.shutDown()
            settings.remove()
        }
    }

    nonisolated private static func identity(_ model: String, _ chip: String, fans: Int) -> MacIdentity {
        MacIdentity(computerName: "Mac", marketingName: model, modelIdentifier: model, chip: chip, cpuCores: 10, gpuCores: 10, memoryGB: 16, fanCount: fans, colorCode: nil)
    }

    /// The sensors of a chip, and some that nobody has a name for.
    nonisolated private static func keys(of chip: String) -> [String] {
        let table = SensorCatalog.table(for: chip)
        return (table.map { $0.superCores + $0.performance + $0.efficiency + $0.gpu + $0.memory } ?? []) + ["TB0T", "TH0x", "TVA0", "Tz11"]
    }

    @Test(arguments: machines) func aWholeDay(on machine: Machine) async throws {
        #expect(machine.chip != "?" && machine.fans >= 0)
        for firmware in machine.fans > 0 ? FakeSMC.Generation.allCases : [.m1] {
            let mac = PretendMac(Self.identity(machine.model, machine.chip, fans: machine.fans), keys: Self.keys(of: machine.chip), firmware: firmware)
            let desk = try await Desk(mac)
            #expect(desk.model.body?.fanCount == machine.fans, "the 3D Mac has other fans")
            try await live(on: desk, "\(machine.model) with \(firmware)")
            await desk.close()
        }
    }

    private func live(on desk: Desk, _ name: Comment) async throws {
        let mac = desk.mac, model = desk.model, count = mac.identity.fanCount
        var fans = await mac.look
        // Quiet. Waft shows what there is and touches nothing.
        await desk.wait(6)
        #expect(model.hottest(.cpu) == 45 && model.hottest(.gpu) == 45 && model.menuBar.temperature == "45°", name)
        #expect(model.fans.count == count && model.hasFans == (count > 0), name)
        fans = await mac.look
        #expect(!fans.isTouched, name)
        guard count > 0 else {
            // Nothing to control, whatever someone clicks.
            for mode in FanMode.allCases { model.select(mode); await desk.wait(2) }
            fans = await mac.look
            #expect(!fans.isTouched && model.control == .system && model.problem == nil, name)
            return
        }

        // It gets warm slowly. Smart follows, and never goes back on the way up.
        model.select(.smart)
        await desk.wait(4)
        fans = await mac.look
        #expect(fans.isWithMacOS, "\(name): a cool Mac doesn't need Waft")
        var last = 0.0
        for degrees in stride(from: 46.0, through: 92, by: 2) {
            await mac.warm(to: degrees)
            await desk.wait(4)
            let levels = await mac.look.levels
            if model.control == .waft {
                #expect(levels.allSatisfy { $0 > last - 0.01 && $0 < 1.001 }, "\(name) at \(degrees)°")
                last = levels.min()!
            }
        }
        #expect(last > 0.95 && model.control == .waft, name)
        #expect(model.shownFans.allSatisfy { $0.level > 0.9 }, name)

        // Too hot. The helper decides by itself, and says so.
        await mac.warm(to: 97)
        await desk.wait(4)
        fans = await mac.look
        #expect(model.control == .protecting && fans.levels.allSatisfy { $0 == 1 }, name)

        // It cools down, and after a while macOS can have the fans.
        await mac.warm(to: 45)
        await desk.wait(300)
        fans = await mac.look
        #expect(fans.isWithMacOS && model.mode == .smart && model.isResting, name)

        model.select(.max)
        await desk.wait(20)
        fans = await mac.look
        #expect(fans.levels.allSatisfy { $0 == 1 } && model.control == .waft, name)
        #expect(model.fans.allSatisfy { $0.level > 0.98 }, name)

        // The Mac sleeps with macOS in charge, and carries on where it was.
        await mac.fallAsleep()
        fans = await mac.look
        #expect(fans.isWithMacOS, name)
        await desk.wait(2)
        #expect(model.control == .asleep, name)
        await mac.wakeUp()
        await desk.wait(4)
        fans = await mac.look
        #expect(model.control == .waft && fans.levels.allSatisfy { $0 == 1 }, name)

        model.select(.manual)
        model.setManualLevel(0.3, fan: 0)
        await desk.wait(20)
        fans = await mac.look
        #expect(fans.levels.allSatisfy { abs($0 - 0.3) < 0.01 } && model.control == .waft, name)

        // They slow down first, and then macOS has them.
        model.select(.system)
        await desk.wait(4)
        #expect(model.isWindingDown, name)
        await desk.wait(16)
        fans = await mac.look
        #expect(fans.isWithMacOS && model.control == .system && model.problem == nil, name)

        // If Waft crashes, the helper hears nothing more.
        model.select(.max)
        await desk.wait(4)
        fans = await mac.look
        #expect(!fans.isWithMacOS, name)
        await mac.pass(20)
        fans = await mac.look
        #expect(fans.isWithMacOS, "\(name): Waft was gone and the fans stayed")

        let sentences = desk.said + [FanProblem.otherApp, .refused, .unreachable].map { $0.message(model.fansWord) }
        #expect(Set(sentences).count >= 8 && !sentences.contains(""), name)
        if count == 1 { #expect(!sentences.contains { $0.contains(/\bfans\b/) }, "\(name) has only one fan") }
        else { #expect(!sentences.contains { $0.contains(/\bthe fan\b/) }, "\(name) has more than one fan") }
        #expect(Set((0..<count).map { FanNames.name($0, of: count) }).count == count, name)
    }

    /// Waft has never heard of it: no 3D model and no names for its sensors. The rest has to work all the same.
    @Test(arguments: FakeSMC.Generation.allCases) func aMacFromTheFuture(with firmware: FakeSMC.Generation) async throws {
        let mac = PretendMac(Self.identity("Mac29,3", "M9 Pro", fans: 3), keys: ["Tp9a", "Te9b", "Tg9c", "TB0T", "Tz11"], firmware: firmware)
        let desk = try await Desk(mac)
        #expect(desk.model.body == nil)
        try await live(on: desk, "a Mac from the future with \(firmware)")
        await desk.close()
    }

    /// Without a temperature nobody could protect the Mac, so Waft keeps its hands off.
    @Test func sensorsThatSayNothing() async throws {
        let mac = PretendMac(Self.identity("Mac16,10", "M4", fans: 1), keys: Self.keys(of: "M4"), firmware: .m4, temperature: nil)
        let desk = try await Desk(mac)
        #expect(desk.model.hottestCore == nil && desk.model.menuBar.temperature != nil)
        for mode in [FanMode.smart, .manual, .max] {
            desk.model.select(mode)
            await desk.wait(4)
            let fans = await mac.look
            #expect(fans.isWithMacOS && !fans.isTouched, "\(mode)")
        }
        #expect(desk.model.problem == .refused)
        await desk.close()
    }

    /// In a virtual Mac there are no sensors and no fans at all.
    @Test func aVirtualMac() async throws {
        let desk = try await Desk(PretendMac(Self.identity("VirtualMac2,1", "M4 (Virtual)", fans: 0), keys: [], firmware: .m1, temperature: nil))
        await desk.wait(6)
        #expect(!desk.model.hasFans && desk.model.fans.isEmpty && desk.model.visibleSensors.isEmpty && desk.model.hottestCore == nil && desk.model.body == nil)
        await desk.close()
    }

    /// Nobody has tried Waft on every Mac with every macOS. If a fan reads nonsense somewhere, Waft still has to open there.
    @Test(arguments: ["F0Ac", "F0Mn", "F0Mx"] as [FourCC], [-1e30, -1, 20_001, 1e30]) func aFanThatReadsNonsense(key: FourCC, value: Double) {
        let smc = FakeSMC()
        smc.values[key] = value
        let fans = Fan.readAll(smc)
        #expect(fans.map(\.id) == (key == "F0Mx" ? [1] : [0, 1]), "one with sensible limits can be controlled, whatever it says about its speed")
        for speed in fans.flatMap({ [$0.rpm, $0.minimum, $0.maximum, $0.rpm(atLevel: 0.5)] }) { #expect((0...20_000).contains(speed)) }
        smc.values["FNum"] = value
        #expect(Fan.readAll(smc).count <= 2)
    }

    /// Without graphics there's no 3D Mac. Its picture takes over, and everything else goes on.
    @Test func aMacWithoutGraphics() async throws {
        struct NoGraphics: Error {}
        AccessibilityTests.startApp()
        let stage = StageModel(), body = try #require(MacBodies.body(model: "Mac16,10", marketingName: "")), mac = Self.identity("Mac16,10", "M4", fans: 1)
        stage.build = { _, _, _, _ in throw NoGraphics() }
        await stage.load(body: body, finish: .matching(artwork: nil), mac: mac)
        #expect(stage.hasFailed && stage.stage == nil && stage.poster == nil && !stage.isLive && !stage.canLookInside && stage.labels.isEmpty)
        stage.toggleInside()
        stage.updateLabels(size: CGSize(width: 1000, height: 700))
        #expect(stage.stage == nil)
    }

    /// macOS knows the Macs it runs on. If Apple releases another, this is where it shows.
    @Test func noMacIsMissing() throws {
        let folder = URL(filePath: "/System/Library/CoreServices/CoreTypes.bundle/Contents"), files = FileManager.default
        let bundles = try files.contentsOfDirectory(at: folder.appending(path: "Library"), includingPropertiesForKeys: nil).map { $0.appending(path: "Contents/Info.plist") }
        var names: Set<String> = []
        for file in [folder.appending(path: "Info.plist")] + bundles {
            guard let data = try? Data(contentsOf: file), let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            for type in info["UTExportedTypeDeclarations"] as? [[String: Any]] ?? [] {
                let codes = (type["UTTypeTagSpecification"] as? [String: Any])?["com.apple.device-model-code"]
                names.formUnion(codes as? [String] ?? (codes as? String).map { [$0] } ?? [])
            }
        }
        // Intel Macs have the same kind of names with lower numbers.
        let silicon = names.filter { $0.wholeMatch(of: /(Mac(1[3-9]|[2-9]\d)|MacBookAir10|MacBookPro1[78]|Macmini9|iMac21),\d+/) != nil }
        #expect(silicon.count > 40, "macOS keeps its list somewhere else now")
        #expect(silicon.subtracting(Self.machines.map(\.model)).sorted() == [], "Waft doesn't know these yet")
    }
}
