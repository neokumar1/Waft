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
    var temperature = 60.0
    /// Holds back every answer about speeds until someone calls `answer`.
    var isSlow = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private(set) var log: [String] = []

    static let mac = MacIdentity(computerName: "Mac", marketingName: "Mac mini", modelIdentifier: "Mac99,1", chip: "M4", cpuCores: 10, gpuCores: 10,
                                 memoryGB: 16, fanCount: 2, colorCode: nil)

    func leaveOut(_ count: Int) { missing = count }
    func warm(to degrees: Double) { temperature = degrees }
    func beSlow() { isSlow = true }
    func stopAnswering() { isAnswering = false }
    func answer() {
        isSlow = false
        held.forEach { $0.resume() }
        held = []
    }

    func identify() -> (mac: MacIdentity, sensors: [Sensor]) { (Self.mac, SensorCatalog.named(chip: "M4")) }
    func readFans() -> [Fan] { fans.dropLast(missing) }
    /// How many sensors each reading asked for.
    private(set) var asked: [Int] = []
    func read(_ keys: [FourCC]) -> Snapshot {
        asked.append(keys.count)
        return Snapshot(temperatures: Dictionary(uniqueKeysWithValues: keys.prefix(8).map { ($0, temperature) }), fans: readFans())
    }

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
    func update(to program: Data) -> Bool {
        log.append("update")
        return isAnswering
    }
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
    private func until(_ isDone: () async -> Bool, _ note: Comment = "it never happened", limit: Duration = .seconds(30)) async {
        let end = ContinuousClock.now + limit
        while await !isDone() {
            guard ContinuousClock.now < end else { Issue.record(note); return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Nothing comes between Waft's first reading and its wait for the next one, however busy the Mac is.
    private func startAndWaitForThePause() async {
        let before = model.history.samples.count
        model.start(opensWindow: false)
        await until { model.history.samples.count > before }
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

    /// A fresh copy of Waft may come while the fans are steady, whoever has them, but not while anything is going on.
    @Test func waftOnlyRestartsWhileNothingHappens() async {
        model.preferences.isWelcomed = true
        model.finishWelcome()
        #expect(model.isQuiet)
        for mode in [FanMode.smart, .manual, .max] {
            model.select(mode)
            #expect(!model.isQuiet, "\(mode) has only just been chosen")
            await until({ model.control == .waft && model.pursuing == nil }, "\(mode) never settled")
            model.dismissInvitation()
            await until({ model.isQuiet }, "\(mode) holds the fans steady")
        }
        model.select(.system)
        #expect(!model.isQuiet, "the fans are still winding down")
        await until({ model.control == .system && !model.isWindingDown && !model.isTakingOver }, "the fans never went back", limit: .seconds(20))
        await until { model.isQuiet }
        model.viewerAppeared()
        #expect(!model.isQuiet)
        model.viewerDisappeared()
        #expect(model.isQuiet)
        model.preferences.staysInMenuBar = false
        #expect(!model.isQuiet)
    }

    /// The helper gives the fans back when nobody holds them, or when it's told to. Neither may happen in between.
    @Test(arguments: [FanMode.smart, .manual, .max]) func theFansNeverNoticeAFreshCopy(_ mode: FanMode) async throws {
        model.linkFans(false)
        model.select(mode)
        await until { model.control == .waft }
        if mode == .manual { model.setManualLevel(0.5, fan: 1) }
        await until {
            let log = await device.log
            return mode == .manual ? log.contains("set 1500 3600") : log.contains { $0.hasPrefix("set") }
        }
        await until { model.pursuing == nil }
        let speeds = await device.fans, before = await device.log.count
        // Written down and read again, as it is between two copies.
        let handover = try JSONDecoder().decode(Handover.self, from: JSONEncoder().encode(model.handover))
        let next = AppModel(preferences: model.preferences, sensors: model.sensors, reader: device, client: device, helper: HelperInstaller(state: .installed))
        next.resume(handover)
        next.start(opensWindow: false)
        await until({ next.control == .waft }, "the fresh copy never took hold")
        #expect(next.mode == mode && next.manualLevels == model.manualLevels)
        model.hasSuccessor = true
        await model.shutDown()
        let log = await device.log.dropFirst(before)
        #expect(!log.contains("release") && log.contains("disconnect") && log.contains { $0.hasPrefix("set") }, "\(log)")
        for (old, new) in zip(speeds, await device.fans) { #expect(abs(old.rpm - new.rpm) < 60, "a fan went from \(old.rpm) to \(new.rpm)") }
        // Without a fresh copy, quitting gives them back.
        await next.shutDown()
        #expect(await device.log.contains("release"))
    }

    /// The chip can warm up while a fresh copy opens. The old one keeps up with that, so the fresh one mustn't start from further back.
    @Test func smartKeepsItsPaceInAFreshCopy() async {
        model.select(.smart)
        await until { model.control == .waft }
        var handover = model.handover
        await device.warm(to: 80)
        model.clock = { .now + .seconds(2) }
        await model.tick()
        let before = await device.fans.map(\.rpm)
        // Opening it took another second and a half.
        handover.samples[handover.samples.count - 1].date -= 3.5
        let next = AppModel(preferences: model.preferences, sensors: model.sensors, reader: device, client: device, helper: HelperInstaller(state: .installed))
        next.resume(handover)
        next.start(opensWindow: false)
        await until { next.control == .waft }
        let after = await device.fans.map(\.rpm)
        #expect(zip(before, after).allSatisfy { $0 <= $1 }, "the fans slowed down from \(before) to \(after)")
        await next.shutDown()
    }

    /// Nearly everyone sees a message at some point. One that nobody answers mustn't keep 300 MB, and mustn't get lost either.
    @Test func anOpenMessageOutlivesTheRestart() async throws {
        model.preferences.isWelcomed = true
        model.finishWelcome()
        model.select(.max)
        await until { model.invitation == .macWorks }
        await until({ model.isQuiet }, "the message holds up the restart")
        await device.stopAnswering()
        await model.tick()
        #expect(model.problem == .unreachable && model.isQuiet, "a problem with the fans holds it up")
        let handover = try JSONDecoder().decode(Handover.self, from: JSONEncoder().encode(model.handover))
        let next = AppModel(preferences: model.preferences, sensors: model.sensors, reader: device, client: device, helper: HelperInstaller(state: .installed))
        next.resume(handover)
        #expect(next.invitation == .macWorks && next.problem == .unreachable)
    }

    /// Another account can have a Waft of its own. With one set of fans, the two would change them back and forth.
    @Test func theAccountInFrontHasTheFans() async {
        model.workspace = NotificationCenter()
        func hear(_ name: Notification.Name) { model.workspace.post(name: name, object: nil) }
        model.select(.max)
        await until { model.control == .waft && model.pursuing == nil }
        model.start(opensWindow: false)
        model.viewerAppeared()
        #expect(!model.isIdle && model.handover.isAway == false)
        hear(NSWorkspace.screensDidSleepNotification)
        #expect(!model.isAway && model.isScreenOff)
        let before = await device.log.count
        hear(NSWorkspace.sessionDidResignActiveNotification)
        await until { model.control == .system }
        let after = await device.log.count
        await model.tick()
        let log = await device.log
        // Both accounts talk to the same helper, so giving the fans back would take them from the other one.
        #expect(log.dropFirst(before).contains("disconnect") && !log.contains("release"), "\(log)")
        #expect(!log.dropFirst(after).contains { $0.hasPrefix("set") }, "\(log)")
        #expect(model.mode == .max && model.problem == nil && model.handover.isAway == true)
        // The display is the other account's now, and says nothing about this one.
        hear(NSWorkspace.screensDidWakeNotification)
        #expect(model.isIdle)
        hear(NSWorkspace.screensDidSleepNotification)
        hear(NSWorkspace.sessionDidBecomeActiveNotification)
        await until { model.control == .waft }
        #expect(await device.log.last { $0.hasPrefix("set") } == "set 5300 5700")
        #expect(!model.isIdle && !model.isScreenOff, "someone's looking again, even if macOS didn't say that the display woke")
        await model.shutDown()
    }

    /// macOS tells only a Waft that's already running. A fresh copy has to look for itself, or both accounts would run the fans.
    @Test(arguments: [(false, true, false, true), (true, true, false, true), (true, false, false, true), (true, false, true, false), (false, false, false, false), (false, true, true, false)])
    func aFreshCopyKnowsWhoIsInFront(wasAway: Bool, wasInFront: Bool, isInFront: Bool, isAway: Bool) async {
        model.select(.max)
        await until { model.control == .waft }
        var handover = model.handover
        (handover.isAway, handover.wasInFront) = (wasAway, wasInFront)
        let next = AppModel(preferences: model.preferences, sensors: model.sensors, reader: device, client: device, helper: HelperInstaller(state: .installed))
        next.isInFront = { isInFront }
        next.resume(handover)
        #expect(next.isAway == isAway)
        let before = await device.log.count
        next.start(opensWindow: false)
        await until { next.mode == .max && next.history.samples.count > handover.samples.count }
        await next.tick()
        #expect(await device.log.dropFirst(before).contains { $0.hasPrefix("set") } == !isAway)
        await next.shutDown()
    }

    /// Opening a fresh copy can take long on a busy Mac, and the helper takes the fans from one that keeps quiet for ten seconds.
    @Test func theFansAreHeldWhileAFreshCopyOpens() async {
        AccessibilityTests.startApp()
        model.preferences.isWelcomed = true
        model.finishWelcome()
        model.select(.max)
        await until { model.control == .waft }
        model.quietTime = .zero
        model.openFreshCopy = { [self] _ in
            #expect(model.hasSuccessor, "it may ask this one to quit before macOS says that it's open")
            let before = await device.log.count { $0.hasPrefix("set") }
            await until({ await device.log.count { $0.hasPrefix("set") } > before + 1 }, "the helper hears nothing")
            return false
        }
        model.windowOpened()
        model.start(opensWindow: false)
        // Other tests open windows in the meantime, and Waft waits for those to close.
        await until({ model.hasSuccessor }, limit: .seconds(120))
        await until({ !model.hasSuccessor }, "it didn't open, so this one stays in charge", limit: .seconds(60))
        await model.shutDown()
        #expect(await device.log.contains("release"))
    }

    /// With a new helper, Smart waits to be chosen again, and what was chosen last is what counts.
    @Test func aFreshCopyDoesNotStartSmartByItself() async {
        model.preferences.smartWasOn = true
        let next = AppModel(preferences: model.preferences, sensors: model.sensors, reader: device, client: device, helper: HelperInstaller(state: .installed))
        next.resume(model.handover)
        next.start(opensWindow: false)
        await until { next.isReady }
        #expect(next.mode == .system)
        await next.shutDown()
    }

    /// A chip at about 100 degrees mustn't make everything in the menu bar jump back and forth.
    @Test func theMenuBarMakesRoomForAThirdDigitOnce() async {
        model.preferences.usesFahrenheit = false
        var room: [Bool] = []
        for degrees in [60.0, 99, 100, 99, 95, 101, 85, 99] {
            await device.warm(to: degrees)
            await model.tick()
            room.append(model.menuBar.hasThreeDigits)
        }
        #expect(room == [false, false, true, true, true, true, false, false])
        model.preferences.usesFahrenheit = true
        model.updateMenuBar()
        #expect(model.menuBar.hasThreeDigits)
    }

    /// VoiceOver hears both fans by name, however little fits in the menu bar.
    @Test func voiceOverHearsWhatTheMenuBarSays() {
        model.preferences.usesFahrenheit = false
        let said = [MenuBarContent.icon, .temperature, .fanSpeed, .both].map { content in
            model.preferences.menuBar = content
            model.updateMenuBar()
            return model.menuBarSpoken
        }
        let fans = "Left fan \(1500.formatted()) rpm, Right fan \(2260.formatted()) rpm"
        #expect(said == ["Waft", "Waft, 60 degrees Celsius", "Waft, \(fans)", "Waft, 60 degrees Celsius, \(fans)"])
    }

    /// After an update of Waft, the helper that's installed makes room for the new one, before anyone needs it.
    @Test(arguments: [true, false]) func anOutdatedHelperIsReplacedWithoutAsking(itAgrees: Bool) async {
        if !itAgrees { await device.stopAnswering() }
        model.preferences.smartWasOn = true
        let next = AppModel(preferences: model.preferences, sensors: model.sensors, reader: device, client: device, helper: HelperInstaller(state: .outdated))
        next.start(opensWindow: false)
        await until { next.isReady }
        #expect(await device.log.first == "update")
        #expect(next.helper.state == (itAgrees ? .installed : .outdated), "if it refuses, an administrator has to allow it")
        #expect(next.mode == (itAgrees ? .smart : .system))
        await next.shutDown()
    }

    @Test func waftReadsLessWhileNobodyIsLooking() async {
        let all = await device.asked.last ?? 0, some = model.sensors.count { $0.group == .cpu || $0.group == .gpu }
        #expect(all == model.sensors.count && some < all && model.isIdle, "the first reading is a full one")
        let temperatures = model.temperatures
        await model.tick()
        #expect(await device.asked.last == some && model.temperatures.keys == temperatures.keys, "what isn't read again is kept")
        // The menu and the window show everything, and at once. The pause is so long that waiting for it would show.
        model.idleInterval = .seconds(120)
        await startAndWaitForThePause()
        let before = await device.asked.count
        model.viewerAppeared()
        #expect(!model.isIdle)
        await until({ await device.asked.dropFirst(before).contains(all) }, "it waited for the next reading", limit: .seconds(30))
        // Nobody sees an open window on a display that sleeps, and once it wakes nobody should see old numbers.
        model.isScreenOff = true
        #expect(model.isIdle)
        let asleep = await device.asked.count
        await model.tick()
        #expect(await device.asked.last == some)
        model.isScreenOff = false
        #expect(!model.isIdle)
        await until({ await device.asked.dropFirst(asleep).contains(all) }, "it waited for the next reading", limit: .seconds(30))
        model.viewerDisappeared()
        #expect(model.isIdle)
        // An alert mustn't come late, and the helper has to hear from Waft every few seconds.
        model.preferences.alertEnabled = true
        #expect(!model.isIdle)
        model.preferences.alertEnabled = false
        model.select(.max)
        #expect(!model.isIdle)
        await model.shutDown()
    }

    /// While macOS has the fans anyway, Smart needs no more readings than System does.
    @Test func smartReadsLessWhileTheMacIsCool() async {
        await device.warm(to: 40)
        await model.tick()
        model.select(.smart)
        #expect(!model.isIdle, "it hasn't looked yet")
        await until { model.isResting }
        #expect(model.isIdle && model.control == .system)
        model.viewerAppeared()
        #expect(!model.isIdle)
        model.viewerDisappeared()
        model.preferences.alertEnabled = true
        #expect(!model.isIdle)
        model.preferences.alertEnabled = false
        await device.warm(to: 90)
        let later = ContinuousClock.now + .seconds(5)
        model.clock = { later }
        await model.tick()
        #expect(model.control == .waft && !model.isIdle, "the helper has to hear from Waft every few seconds")
    }

    /// Smart takes the fans while Waft is already waiting for its next reading. That wait is so long here that it would show.
    @Test func theHelperHearsFromSmartSoonAfterItTakesTheFans() async {
        await device.warm(to: 40)
        await model.tick()
        model.select(.smart)
        await until { model.isResting }
        model.idleInterval = .seconds(120)
        await startAndWaitForThePause()
        await device.warm(to: 90)
        model.clock = { .now + .seconds(5) }
        // One reading ahead of time, with nobody looking when it's done.
        model.viewerAppeared()
        model.viewerDisappeared()
        await until { model.control == .waft }
        let before = await device.log.count { $0.hasPrefix("set") }
        await until({ await device.log.count { $0.hasPrefix("set") } > before }, "it waited for the long pause to end")
        await model.shutDown()
    }

    @Test func theOutcomeIsSaidInAFewWords() {
        func says(_ outcome: FanOutcome, inFahrenheit: Bool = false) -> String { FanOutcomeRow.sentence(outcome, inFahrenheit: inFahrenheit) }
        #expect(says(.gain(FanGain(cooler: 9.2, faster: 2940))) == "9° cooler for \(2900.formatted()) rpm more")
        #expect(says(.gain(FanGain(cooler: 9.2, faster: 2940)), inFahrenheit: true) == "17° cooler for \(2900.formatted()) rpm more")
        #expect(says(.gain(FanGain(cooler: -4, faster: -1200))) == "4° warmer for \(1200.formatted()) rpm less")
        #expect(says(.same(faster: 2940)) == "No clear difference with \(2900.formatted()) rpm more")
        #expect(says(.same(faster: -2940)) == "No clear difference with \(2900.formatted()) rpm less")
        #expect(says(.comparing(0.5)) != says(.comparing(1)), "it has to say what it's still waiting for")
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

    /// It waits, comes once, and comes again only after the Mac has cooled.
    @Test func anAlertComesOnceForEveryHotSpell() {
        let alert = TemperatureAlert(), preferences = model.preferences, start = Date.now
        (preferences.alertEnabled, preferences.alertSeconds, preferences.alertTemperature) = (true, 30, 90)
        var second = 0.0, sent: [Double] = []
        alert.send = { _ in sent.append(second) }
        for (time, degrees) in [(0.0, 91.0), (20, 89), (25, 91), (54, 95), (55, 95), (57, 99), (90, 86), (95, 95), (130, 95), (140, 84), (150, 90), (179, 90), (181, 90)] {
            second = time
            alert.update(temperature: degrees, preferences: preferences, now: start.addingTimeInterval(time))
        }
        #expect(sent == [55, 181], "short dips start the wait again, and only five degrees less end a hot spell")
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

    /// Some Macs take half a minute to let go of their fans. Smart asks for them when the chip gets hot, so
    /// that's no time for the menu bar and the alert to stand still.
    @Test func readingsGoOnWhileSmartTakesTheFans() async {
        await device.warm(to: 40)
        await model.tick()
        model.select(.smart)
        model.start(opensWindow: false)
        await until({ model.isResting }, "it's cool enough for macOS to keep the fans")
        await device.beSlow()
        for degrees in [90.0, 95] {
            await device.warm(to: degrees)
            // Someone looks, so the next reading comes at once.
            model.viewerAppeared()
            await until({ model.hottestCore == degrees }, "the readings waited for the fans")
            await until({ await device.log.contains { $0.hasPrefix("set") } }, "Smart never asked for the fans")
        }
        #expect(model.control == .system && !model.isQuiet, "the helper hasn't answered yet")
        await device.answer()
        await until({ model.control == .waft }, "Smart never got the fans")
        await model.shutDown()
    }

    /// The same when Waft opens on a warm Mac with Smart on, because the first round asks for the fans too.
    @Test func readingsGoOnWhileWaftOpens() async {
        model.preferences.smartWasOn = true
        await device.warm(to: 90)
        await device.beSlow()
        model.start(opensWindow: false)
        await until({ await device.log.contains { $0.hasPrefix("set") } }, "Smart never asked for the fans")
        await device.warm(to: 95)
        model.viewerAppeared()
        await until({ model.hottestCore == 95 }, "the readings waited for the fans")
        await device.answer()
        await until({ model.control == .waft }, "Smart never got the fans")
        await model.shutDown()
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

    @Test func choosingSystemClearsAnOldProblemToo() async {
        await device.stopAnswering()
        model.select(.max)
        await until { model.problem == .unreachable }
        model.select(.system)
        #expect(model.problem == nil && model.mode == .system)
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

/// macOS learns about a new Mac with an update, and until then has no picture of it.
@MainActor @Suite struct NewestColours {
    private func finish(_ model: String, _ name: String, code: Int?) -> String {
        MacArtwork.finish(of: MacIdentity(computerName: "", marketingName: name, modelIdentifier: model, chip: "M9", cpuCores: 8, gpuCores: 8, memoryGB: 16, fanCount: 1, colorCode: code)).name
    }

    @Test func comeFromTheNewestRelativeThatMacOSKnows() {
        #expect(finish("Mac99,1", "MacBook Pro (16-inch, M9)", code: 9) == "space-black")
        #expect(finish("Mac99,1", "MacBook Pro (14-inch, M9)", code: 1) == "silver")
        #expect(finish("Mac99,1", "MacBook Air (13-inch, M9)", code: 7) == "midnight")
        #expect(finish("Mac99,1", "iMac (24-inch, 2030)", code: 14) == "orange")
        // This was a red one until 2023.
        #expect(finish("Mac99,1", "iMac (24-inch, 2030)", code: 6) == "silver")
        #expect(finish("Mac17,10", "MacBook Pro (16-inch)", code: 9) == "space-black")
    }

    @Test func askTheNewestRelativesFirst() throws {
        let pros = MacArtwork.relatives(of: MacIdentity(computerName: "", marketingName: "MacBook Pro (16-inch, M9)", modelIdentifier: "Mac99,1", chip: "M9", cpuCores: 8, gpuCores: 8, memoryGB: 16, fanCount: 2, colorCode: 1))
        // Across the 13-, 14- and 16-inch, and from Apple's new names to its old ones.
        let places = try ["Mac17,10", "Mac16,1", "Mac14,7", "MacBookPro18,2", "MacBookPro17,1"].map { try #require(pros.firstIndex(of: $0)) }
        #expect(places == places.sorted())
        #expect(!pros.contains { $0.contains("Air") || $0 == "Mac16,12" })
    }

    @Test func areSilverWhenNothingTellsThem() {
        #expect(finish("Mac99,1", "MacBook Pro (16-inch, M9)", code: nil) == "silver")
        #expect(finish("Mac99,1", "MacBook Pro (16-inch, M9)", code: 63) == "silver")
        #expect(finish("Mac99,1", "Something new", code: 9) == "silver")
    }
}

struct HistoryTitles {
    private func title(after seconds: Double) -> String {
        var history = History()
        for second in [0, seconds] { history.append(Sample(date: Date(timeIntervalSinceReferenceDate: second), cpu: 50, gpu: 45, fanRPM: [], watts: nil)) }
        return history.title
    }

    @Test func sayHowFarBackTheChartGoes() {
        #expect(History().title == "Last minute")
        #expect(title(after: 60) == "Last minute")
        #expect(title(after: 300) == "Last 5 minutes")
        #expect(title(after: 3600) == "Last hour")
        #expect(title(after: 3650) == "Last hour")
    }
}
