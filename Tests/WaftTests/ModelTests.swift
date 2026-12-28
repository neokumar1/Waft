import AppKit
import Testing
import WaftCore
import WaftStage
@testable import Waft

/// A Mac with two fans, and the helper that sets them.
private actor PretendMac: HardwareReader, FanHelper {
    var fans = [Fan(id: 0, rpm: 1500, minimum: 1500, maximum: 5300), Fan(id: 1, rpm: 2260, minimum: 1500, maximum: 5700)]
    /// How many fans the next readings leave out.
    var missing = 0
    var isAnswering = true
    /// Holds back every answer about speeds until someone calls `answer`.
    var isSlow = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var log: [String] = []

    static let mac = MacIdentity(computerName: "Mac", marketingName: "Mac mini", modelIdentifier: "Mac99,1", chip: "M4", cpuCores: 10, gpuCores: 10,
                                 memoryGB: 16, fanCount: 2, colorCode: nil)

    func leaveOut(_ count: Int) { missing = count }
    func beSlow() { isSlow = true }
    func stopAnswering() { isAnswering = false }
    func answer() {
        isSlow = false
        held.forEach { $0.resume() }
        held = []
    }

    func identify() -> (mac: MacIdentity, sensors: [Sensor]) { (Self.mac, SensorCatalog.named(chip: "M4")) }
    func readFans() -> [Fan] { fans.dropLast(missing) }
    func read(_ keys: [FourCC]) -> Snapshot { Snapshot(temperatures: Dictionary(uniqueKeysWithValues: keys.prefix(8).map { ($0, 60) }), fans: readFans()) }

    func setSpeeds(_ rpm: [Double]) async -> FanControlState? {
        log.append("set \(rpm.map { String(Int($0)) }.joined(separator: " "))")
        if isSlow { await withCheckedContinuation { held.append($0) } }
        guard isAnswering else { return nil }
        guard rpm.count == fans.count else { return .refused }
        for index in fans.indices { fans[index].rpm = rpm[index] }
        return .waft
    }
    func release() { log.append("release") }
    func wake() { log.append("wake") }
    func disconnect() { log.append("disconnect") }
}

@MainActor @Suite final class ModelTests {
    private let device = PretendMac()
    private let settings: TemporarySettings
    private let model: AppModel

    init() async throws {
        settings = try TemporarySettings()
        let preferences = Preferences(defaults: settings.defaults)
        preferences.acceptedModel = PretendMac.mac.modelIdentifier
        model = AppModel(preferences: preferences, mac: PretendMac.mac, sensors: await device.identify().sensors, reader: device, client: device, helper: HelperInstaller(state: .installed))
        await model.tick()
    }

    deinit { settings.remove() }

    /// Lets the work a click has started finish.
    private func until(_ isDone: () async -> Bool, _ note: Comment = "it never happened", limit: Duration = .seconds(5)) async {
        let end = ContinuousClock.now + limit
        while await !isDone() {
            guard ContinuousClock.now < end else { Issue.record(note); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aMissedFanReadingChangesNothing() async {
        model.preferences.fansLinked = false
        model.select(.manual)
        model.setManualLevel(0.5, fan: 1)
        await until { await device.log.contains("set 1500 3600") }
        for missing in [1, 2, 1] {
            await device.leaveOut(missing)
            await model.tick()
            #expect(model.fans.count == 2 && model.manualLevels == [0, 0.5])
            #expect(model.mode == .manual && model.control == .waft && model.problem == nil)
        }
        #expect(await device.log.last == "set 1500 3600")
        // But a fan that stays away for ten seconds really can't be read, so macOS should have them.
        for _ in 0..<5 { await model.tick() }
        #expect(model.fans.count == 1)
    }

    @Test func linkedFansShareOneSpeed() async {
        // They rarely run at the same speed when someone picks Manual.
        #expect(model.preferences.fansLinked && model.fans.map(\.level)[0] < model.fans.map(\.level)[1])
        model.select(.manual)
        #expect(model.manualLevels[0] == model.manualLevels[1] && model.manualLevels[0] > 0.1, "the faster one decides")
        model.linkFans(false)
        model.setManualLevel(0.8, fan: 1)
        #expect(model.manualLevels[0] < 0.5 && model.manualLevels[1] == 0.8)
        model.linkFans(true)
        #expect(model.manualLevels == [0.8, 0.8])
        await until { await device.log.last == "set 4540 4860" }
    }

    @Test func onlyARealChangeCountsAsWorking() async {
        // Manual starts at the speed the fans already have.
        model.linkFans(false)
        model.select(.manual)
        await until { model.control == .waft }
        await until({ model.pursuing == nil }, "Manual never settled")
        #expect(model.invitation == nil && !model.events.entries.contains { if case .arrived = $0.event { true } else { false } })
        model.select(.max)
        await until({ model.invitation == .macWorks }, "nobody was asked how it went")
    }

    /// A fresh copy of Waft would give the fans back for a moment, so it mustn't come while Waft has them.
    @Test func waftNeverRestartsWhileItIsNeeded() async {
        model.preferences.isWelcomed = true
        model.finishWelcome()
        #expect(model.isQuiet)
        for mode in [FanMode.smart, .manual, .max] {
            model.select(mode)
            #expect(!model.isQuiet, "\(mode)")
        }
        await until { model.control == .waft }
        model.select(.system)
        #expect(!model.isQuiet, "the fans are still winding down")
        await until({ model.control == .system && !model.isWindingDown && !model.isTakingOver }, "the fans never went back", limit: .seconds(20))
        model.dismissInvitation()
        await until { model.isQuiet }
        model.viewerAppeared()
        #expect(!model.isQuiet)
        model.viewerDisappeared()
        #expect(model.isQuiet)
        model.preferences.smartWasOn = true
        #expect(!model.isQuiet, "a fresh copy would start Smart by itself")
        model.preferences.smartWasOn = false
        model.preferences.staysInMenuBar = false
        #expect(!model.isQuiet)
    }

    /// While the alert is watching, Waft doesn't give its memory back.
    @Test func anAlertThatIsTurnedOffStopsWatching() {
        let alert = TemperatureAlert(), preferences = model.preferences
        (preferences.alertEnabled, preferences.alertSeconds) = (true, 0)
        alert.update(temperature: preferences.alertTemperature + 1, preferences: preferences)
        alert.update(temperature: nil, preferences: preferences)
        #expect(alert.isWatching, "a reading that's missing doesn't mean the Mac has cooled")
        preferences.alertEnabled = false
        alert.update(temperature: preferences.alertTemperature + 1, preferences: preferences)
        #expect(!alert.isWatching)
    }

    /// The table for an M4 has twelve sensors, and the pretend Mac ten cores and eight readings.
    @Test func waftSaysWhenSensorsAreNotCores() {
        #expect(model.coreNote == "8 sensors for 10 cores")
        #expect(AppModel(preferences: model.preferences, mac: PretendMac.mac, sensors: SensorCatalog.named(chip: "M4", cores: [8, 4])).coreNote == nil)
    }

    @Test func macsWithoutFansAreNotOfferedTheirSpeed() {
        #expect(MenuBarContent.choices(hasFans: false) == [.temperature, .icon])
        #expect(MenuBarContent.choices(hasFans: true) == MenuBarContent.allCases)
        // Chosen on a Mac with fans, and brought along to one without.
        #expect(MenuBarContent.allCases.map { $0.shown(hasFans: false) } == [.temperature, .temperature, .temperature, .icon])
        #expect(MenuBarContent.allCases.map { $0.shown(hasFans: true) } == MenuBarContent.allCases)
    }

    @Test func aFreshCopyGoesOnWhereTheLastOneStopped() {
        let next = AppModel(preferences: model.preferences, sensors: model.sensors, reader: device, client: device, helper: HelperInstaller(state: .installed))
        next.resume(model.handover)
        #expect(!model.history.samples.isEmpty && next.history.samples == model.history.samples)
        #expect(next.highs == model.highs && next.events.entries == model.events.entries)
    }

    /// The window waits for this before it shows the Mac.
    @Test func aSlowHelperDoesNotHoldUpTheWindow() async {
        let model = AppModel(preferences: model.preferences, sensors: model.sensors, reader: device, client: device, helper: HelperInstaller(state: .installed))
        await device.beSlow()
        model.select(.max)
        let round = Task { await model.tick() }
        await until({ model.isReady }, "Waft waited for the helper")
        await device.answer()
        await round.value
    }

    @Test func closingTheMenuWhileTakingOverDoesNotInterrupt() async {
        model.viewerAppeared()
        await device.beSlow()
        model.select(.max)
        await until { await device.log.last == "set 5300 5700" }
        model.viewerDisappeared()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(await device.log.last == "set 5300 5700", "the connection was cut in the middle of a request")
        await device.answer()
        await until { model.control == .waft }
        #expect(await !device.log.contains("disconnect"))
    }

    @Test func aFailedRequestStillHangsUpAfterwards() async {
        model.viewerAppeared()
        await device.beSlow()
        await device.stopAnswering()
        model.select(.max)
        await until { await device.log.last == "set 5300 5700" }
        model.viewerDisappeared()
        await device.answer()
        await until { model.problem == .unreachable }
        await until({ await device.log.last == "disconnect" }, "the helper would never exit")
    }

    /// Nothing may take the fans again once they've been given back for good.
    @Test func lettingGoIsFinal() async {
        model.select(.max)
        await until { model.control == .waft }
        await model.stopControlling()
        #expect(await device.log.suffix(2) == ["release", "disconnect"] && model.control == .system)
        try? await Task.sleep(for: .milliseconds(700))
        #expect(await device.log.suffix(2) == ["release", "disconnect"])
    }

    @Test func lettingGoWaitsForARunningRequest() async {
        await device.beSlow()
        model.select(.max)
        await until { await device.log.last == "set 5300 5700" }
        async let done: Void = model.stopControlling()
        try? await Task.sleep(for: .milliseconds(50))
        await device.answer()
        await done
        #expect(await device.log.last { $0 != "disconnect" } == "release" && model.control == .system)
    }

    @Test func aNewChoiceClearsAnOldProblem() async {
        await device.stopAnswering()
        model.select(.max)
        await until { model.problem == .unreachable }
        #expect(model.mode == .system)
        model.select(.manual)
        #expect(model.problem == nil)
    }

    /// Sensors of parts that are switched off stay out of sight until they read something.
    @Test func onlySensorsThatReadSomethingAreShown() async {
        #expect(model.sensors.count > 8 && model.visibleSensors.count == 8)
        #expect(!model.hasBattery)
    }

    @Test func everyRequestForAReportStartsANewOne() async throws {
        let first = model.reportRequest
        model.askForReport(.problem)
        #expect(model.reportRequest != first && model.reportRequest.kind == .problem)
        model.askForReport(.macWorks)
        #expect(try #require(await model.report()).kind == .macWorks)
    }
}

@MainActor @Suite struct StageTests {
    init() { AccessibilityTests.startApp() }

    private func body() throws -> MacBody { try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: "")) }

    /// macOS says that Low Power Mode has changed from a thread of its own.
    @Test func survivesLowPowerModeChanging() async throws {
        let model = StageModel(), body = try body()
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: 2)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = StageNSView(model: model)
        view.stage = stage
        window.contentView = view
        await Task.detached { NotificationCenter.default.post(name: .NSProcessInfoPowerStateDidChange, object: nil) }.value
        try await Task.sleep(for: .milliseconds(50))
        window.contentView = nil
    }

    /// Closing the window stops the drawing of next time's picture. A half-drawn one must never be kept.
    @Test func aCancelledPictureIsNoPicture() async throws {
        let stage = try await MacStage(body: body(), finish: .matching(artwork: nil), chip: "M1 Max", fanCount: 2)
        let drawing = Task { try await stage.openingPicture(width: 1200, height: 800) }
        drawing.cancel()
        await #expect(throws: CancellationError.self) { try await drawing.value }
        #expect(try await stage.openingPicture(width: 1200, height: 800) != nil)
    }

    /// The scene is most of Waft's memory, and closing the window is what frees it.
    @Test func aWindowClosedWhileLoadingLeavesNothingBehind() async throws {
        let model = StageModel(), body = try body()
        let loading = Task { await model.load(body: body, finish: .matching(artwork: nil), mac: PretendMac.mac) }
        await Task.yield()
        loading.cancel()
        model.unload()
        await loading.value
        #expect(model.stage == nil && !model.hasFailed)
    }
}
