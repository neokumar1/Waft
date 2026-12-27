import AppKit
import IOKit.ps
import Observation
import WaftCore
import WaftStage

enum FanMode: String, CaseIterable, Identifiable {
    case system, smart, manual, max
    var id: Self { self }
    var title: String {
        switch self {
        case .system: "System"
        case .smart: "Smart"
        case .manual: "Manual"
        case .max: "Max"
        }
    }
}

/// Why the fans went back to macOS without being asked to.
enum FanProblem: Equatable, Sendable {
    case otherApp, refused, unreachable

    var message: String {
        switch self {
        case .otherApp: "Another app is controlling the fans. Set it to automatic or quit it, then try again."
        case .refused: "This Mac didn’t accept the change, so macOS is still in control."
        case .unreachable: "Waft couldn’t reach its fan helper. Reinstall it in Settings."
        }
    }
}

/// Something worth telling the project. Waft offers once and never insists.
enum Invitation: Equatable { case crashed, macWorks }

/// The app's state: readings coming in, fan requests going out.
@MainActor @Observable
final class AppModel {
    static let interval: Duration = .seconds(2)

    let preferences: Preferences
    let helper = HelperInstaller()
    let details = ComponentDetails()
    let updates = UpdateChecker()
    @ObservationIgnored let events = EventLog()

    private(set) var mac: MacIdentity?
    private(set) var body: MacBody?
    private(set) var artwork: MacArtwork?
    private(set) var sensors: [Sensor] = []
    private(set) var temperatures: [FourCC: Double] = [:]
    private(set) var highs: [FourCC: Double] = [:]
    private(set) var fans: [Fan] = []
    private(set) var watts: Double?
    private(set) var history = History()
    private(set) var isOnBattery = false
    /// Changes only when the text does, so the menu bar isn't redrawn for nothing.
    private(set) var menuBar = MenuBarReading()

    private(set) var mode: FanMode = .system
    private(set) var control: FanControlState = .system {
        didSet {
            if control != oldValue { events.note(.fans(control)) }
            updateActivity()
        }
    }
    /// True while macOS is letting go of the fans, which takes a few seconds on some Macs.
    private(set) var isTakingOver = false
    /// True while Waft slows the fans down before giving them back.
    var isWindingDown: Bool { windDown != nil }
    /// The speeds last asked for, while the fans may still be on their way there.
    private(set) var pursuing: [Double]?
    /// True while Smart leaves the fans to macOS because the Mac is cool.
    private(set) var isResting = false
    private(set) var problem: FanProblem?
    private(set) var invitation: Invitation?
    /// What the report window is about.
    var reportKind = ProblemReport.Kind.problem
    var isShowingFanPrompt = false
    /// Manual speed per fan, from 0 (slowest) to 1 (fastest).
    private(set) var manualLevels: [Double] = []

    @ObservationIgnored private let reader = SensorReader()
    @ObservationIgnored private let client = FanClient()
    @ObservationIgnored private let alerts = TemperatureAlert()
    @ObservationIgnored private var smoother = FanSmoother()
    @ObservationIgnored private var modeAfterPrompt: FanMode?
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private let requests = LatestOnly()
    private var windDown: (plan: WindDown, since: ContinuousClock.Instant)?
    @ObservationIgnored private var follower: Task<Void, Never>?
    @ObservationIgnored private var dragUpdate: Task<Void, Never>?
    @ObservationIgnored private var followUntil = ContinuousClock.now
    @ObservationIgnored private var pursuingSince = ContinuousClock.now
    /// How many of Waft's own windows are open.
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var lastTick = ContinuousClock.now
    @ObservationIgnored private var coolSince: ContinuousClock.Instant?

    init(preferences: Preferences = Preferences(), mac: MacIdentity? = nil, body: MacBody? = nil, sensors: [Sensor] = []) {
        self.preferences = preferences
        self.mac = mac
        self.body = body
        self.sensors = sensors
    }

    var hasFans: Bool { (mac?.fanCount ?? 0) > 0 }
    var hasBattery: Bool { sensors.contains { $0.group == .battery } }
    /// True until someone has confirmed that Waft works on this model.
    var isUnconfirmed: Bool {
        guard let mac else { return false }
        return DebugState.shows("untested") || body?.verified.contains(mac.modelIdentifier) != true
    }
    /// Whether to say so before touching the fans. Once per model is enough.
    var needsNotice: Bool { isUnconfirmed && preferences.acceptedModel != mac?.modelIdentifier }
    var visibleSensors: [Sensor] { sensors.filter { $0.isNamed || $0.group != .other || preferences.showsAllSensors } }

    func start() {
        guard loop == nil else { return }
        events.note(.opened)
        Task { await checkForUpdatesDaily() }
        Task { await lookForCrash() }
        loop = Task {
            let (mac, sensors) = await reader.identify()
            self.sensors = sensors
            artwork = MacArtwork(mac: mac)
            body = MacBodies.body(model: mac.modelIdentifier, marketingName: mac.marketingName)
            self.mac = mac
            if DebugState.shows("private") { self.mac?.computerName = "My Mac" }
            await helper.refresh()
            if mac.fanCount > 0 { events.note(.helper(helper.state)) }
            if viewers > 0, helper.state == .installed { await client.wake() }
            if preferences.smartWasOn, mac.fanCount > 0, helper.state == .installed, !needsNotice {
                mode = .smart
                events.note(.chose(.smart))
            }
            if let shown = FanMode.allCases.first(where: { DebugState.shows($0.rawValue) }) { mode = shown }
            if DebugState.shows("prompt") { isShowingFanPrompt = true }
            if DebugState.shows("crashed") { invitation = .crashed }
            if DebugState.shows("works") { invitation = .macWorks; reportKind = .macWorks }
            if DebugState.shows("problem") { problem = .refused }
            while !Task.isCancelled {
                await tick()
                try? await Task.sleep(for: Self.interval, tolerance: .milliseconds(400))
            }
        }
    }

    // MARK: - Reading

    func hottest(_ group: SensorGroup) -> Double? {
        sensors.lazy.filter { $0.group == group }.compactMap { self.temperatures[$0.key] }.max()
    }

    /// What drives the menu bar, the Smart curve and the alert.
    var hottestCore: Double? { [hottest(.cpu), hottest(.gpu)].compactMap { $0 }.max() }

    var stageReading: StageReading {
        StageReading(
            temperatures: Dictionary(uniqueKeysWithValues: SensorGroup.allCases.compactMap { group in hottest(group).map { (group, $0) } }),
            fans: fans, watts: watts)
    }

    /// One round of readings.
    func tick() async {
        let snapshot = await reader.read(visibleSensors.map(\.key))
        temperatures = snapshot.temperatures
        fans = snapshot.fans
        if DebugState.shows("air") { fans = fans.map { Fan(id: $0.id, rpm: $0.maximum, minimum: $0.minimum, maximum: $0.maximum) } }
        watts = snapshot.watts
        for (key, value) in snapshot.temperatures where value > highs[key] ?? 0 { highs[key] = value }
        history.append(Sample(date: .now, cpu: hottest(.cpu), gpu: hottest(.gpu), fanRPM: fans.map(\.rpm), watts: watts))
        isOnBattery = Self.readIsOnBattery()
        if manualLevels.count != fans.count { manualLevels = fans.map(\.level) }
        updateMenuBar()
        alerts.update(temperature: hottestCore, preferences: preferences)
        await sendFanRequest()
    }

    func updateMenuBar() {
        let temperature = preferences.format(hottestCore)
        // Only two lines fit. Macs with more fans show the fastest.
        let shown = fans.count <= 2 ? fans : fans.max { $0.rpm < $1.rpm }.map { [$0] } ?? []
        let lines = shown.map { fan in
            MenuBarReading.Line(name: shown.count == 2 ? (fan.id == 0 ? "L" : "R") : "", speed: FanNames.short(fan.rpm))
        }
        let next = switch preferences.menuBar {
        case .icon: MenuBarReading()
        case .temperature: MenuBarReading(temperature: temperature)
        case .fanSpeed: lines.isEmpty ? MenuBarReading(temperature: temperature) : MenuBarReading(fans: lines)
        case .both: MenuBarReading(temperature: temperature, fans: lines)
        }
        if next != menuBar { menuBar = next }
    }

    private static func readIsOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return type as String == kIOPSBatteryPowerValue
    }

    // MARK: - Fans

    func select(_ newMode: FanMode) {
        guard newMode != mode else { return }
        problem = nil
        guard newMode == .system || (helper.state == .installed && !needsNotice) else {
            modeAfterPrompt = newMode
            isShowingFanPrompt = true
            return
        }
        events.note(.chose(newMode))
        if newMode == .manual { manualLevels = fans.map(\.level) }
        smoother.reset()
        coolSince = nil
        isResting = false
        mode = newMode
        preferences.smartWasOn = newMode == .smart
        applyNow()
    }

    /// Sends the current choice straight away and watches the fans until they get there.
    private func applyNow() {
        if mode == .max { pursuing = fans.map(\.maximum) }
        if mode == .manual { pursuing = zip(fans, manualLevels).map { $0.rpm(atLevel: $1) } }
        if mode == .smart || mode == .system { pursuing = nil }
        pursuingSince = .now
        followFans()
        Task { await sendFanRequest() }
    }

    /// Reads the fans four times a second while they're changing. The rest of the time
    /// every two seconds is plenty.
    private func followFans() {
        // Long enough for a fan that has just stopped, which can take 11 seconds to start again.
        followUntil = .now + .seconds(14)
        guard follower == nil, !DebugState.isOn else { return }
        follower = Task {
            while !Task.isCancelled, windDown != nil || ContinuousClock.now < followUntil {
                try? await Task.sleep(for: .milliseconds(250), tolerance: .milliseconds(25))
                let latest = await reader.readFans()
                if !latest.isEmpty { fans = latest }
                if let wanted = pursuing, wanted.count == fans.count,
                   zip(fans, wanted).allSatisfy({ abs($0.rpm - $1) < max($1 * 0.05, 100) }) {
                    arrived()
                    followUntil = min(followUntil, .now + .seconds(2))
                }
                if windDown != nil { await sendFanRequest() }
            }
            pursuing = nil
            follower = nil
        }
    }

    private func arrived() {
        pursuing = nil
        events.note(.arrived(seconds: (ContinuousClock.now - pursuingSince) / .seconds(1)))
        guard isUnconfirmed, invitation == nil, preferences.invitedModel != mac?.modelIdentifier else { return }
        preferences.invitedModel = mac?.modelIdentifier
        invitation = .macWorks
    }

    /// Waft's window or menu opened, so a click may be coming.
    func viewerAppeared() {
        viewers += 1
        details.start()
        guard helper.state == .installed, !DebugState.isOn else { return }
        Task { await client.wake() }
    }

    func viewerDisappeared() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { details.stop() }
        disconnectIfIdle()
    }

    private func disconnectIfIdle() {
        guard viewers == 0, control == .system else { return }
        Task { await client.disconnect() }
    }

    func setManualLevel(_ level: Double, fan: Int) {
        guard manualLevels.indices.contains(fan) else { return }
        if preferences.fansLinked {
            manualLevels = manualLevels.map { _ in level }
        } else {
            manualLevels[fan] = level
        }
        // Let the fans follow a drag, but no more than four times a second.
        guard dragUpdate == nil else { return }
        dragUpdate = Task {
            try? await Task.sleep(for: .milliseconds(250))
            dragUpdate = nil
            applyManualLevels()
        }
    }

    /// Applies a slider change right away instead of waiting for the next reading.
    func applyManualLevels() { if mode == .manual { applyNow() } }

    /// The person agreed in the prompt, so set up what's missing and carry on with what they picked.
    func allowFanControl() async {
        isShowingFanPrompt = false
        preferences.acceptedModel = mac?.modelIdentifier
        if helper.state != .installed { await installHelper() }
        if helper.state == .installed, let wanted = modeAfterPrompt { select(wanted) }
        modeAfterPrompt = nil
    }

    func installHelper() async {
        await helper.install()
        noteHelper()
    }

    func removeHelper() async {
        select(.system)
        await letGo()
        await client.disconnect()
        await helper.remove()
        noteHelper()
    }

    private func noteHelper() {
        if let failure = helper.failure { events.note(.helperFailed(code: failure.code)) }
        events.note(.helper(helper.state))
    }

    /// Hands the fans back before quitting. The helper would notice anyway.
    func shutDown() async {
        loop?.cancel()
        follower?.cancel()
        await client.release()
        await client.disconnect()
    }

    private func levels() -> [Double]? {
        guard !fans.isEmpty else { return nil }
        switch mode {
        case .system: return nil
        case .max: return fans.map { _ in 1 }
        case .manual: return manualLevels
        case .smart:
            if preferences.systemOnBattery, isOnBattery { return nil }
            guard let hottestCore else { return nil }
            let now = ContinuousClock.now
            let elapsed = Double((now - lastTick).components.seconds) + Double((now - lastTick).components.attoseconds) / 1e18
            lastTick = now
            let level = smoother.update(target: preferences.curve.speed(at: hottestCore), elapsed: elapsed)
            // Waft can't go below the slowest speed the Mac reports, but macOS can stop the
            // fans altogether. So once the curve has been at the bottom for a while, let it.
            if level > 0.01 { coolSince = nil } else if coolSince == nil { coolSince = now }
            isResting = coolSince.map { now - $0 > .seconds(20) || control == .system } ?? false
            return isResting ? nil : fans.map { _ in level }
        }
    }

    private func sendFanRequest() async {
        guard !DebugState.isOn else { return }
        await requests.run { await sendNewestRequest() }
    }

    private func sendNewestRequest() async {
        guard let levels = levels() else {
            if control != .system { await slowDown() }
            return
        }
        windDown = nil
        let speeds = zip(fans, levels).map { $0.rpm(atLevel: $1) }
        let wait = control == .system ? Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { isTakingOver = true }
        } : nil
        let reply = await client.setSpeeds(speeds)
        wait?.cancel()
        isTakingOver = false
        // The mode may have changed while waiting. Remember that the fans still have to
        // go back; the newer choice is sent next.
        guard mode != .system else {
            if let reply, reply == .waft || reply == .protecting { control = reply }
            return
        }
        switch reply {
        case .waft, .protecting, .asleep:
            control = reply ?? .system
        case .otherApp:
            fallBack(.otherApp)
        case .refused:
            fallBack(.refused)
        case .system, nil:
            fallBack(.unreachable)
        }
    }

    /// Slows the fans before giving them back, so they don't stop dead.
    private func slowDown() async {
        // Smart has already had them at their slowest for a while.
        guard !isResting, control != .asleep else { return await letGo() }
        let current = windDown ?? (WindDown(from: fans.map(\.level)), .now)
        if windDown == nil {
            windDown = current
            pursuing = nil
            followFans()
        }
        let elapsed = (ContinuousClock.now - current.since) / .seconds(1)
        guard let levels = current.plan.levels(after: elapsed, temperature: hottestCore),
              await client.setSpeeds(zip(fans, levels).map { $0.rpm(atLevel: $1) }) == .waft
        else { return await letGo() }
    }

    private func letGo() async {
        await client.release()
        windDown = nil
        control = .system
        disconnectIfIdle()
    }

    /// App Nap would slow the regular messages that tell the helper Waft is still running.
    private func updateActivity() {
        if control != .system, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Controlling the fans")
        } else if control == .system, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
    }

    private func fallBack(_ reason: FanProblem) {
        events.note(.problem(reason))
        mode = .system
        control = .system
        pursuing = nil
        windDown = nil
        problem = reason
    }

    // MARK: - Reports and updates

    /// What there is to share at this moment. Nil until the first reading, which would
    /// otherwise look like a Mac whose fans and sensors can't be read.
    func report() async -> ProblemReport? {
        guard let mac, !history.samples.isEmpty else { return nil }
        let crash = reportKind == .problem ? await Task.detached { CrashSummary.latest() }.value : nil
        return ProblemReport(kind: reportKind, mac: mac, mode: mode, control: control, helper: helper.state, fans: fans,
                             sensors: sensors, temperatures: temperatures, events: events.entries, crash: crash)
    }

    func dismissInvitation() { invitation = nil }

    private func lookForCrash() async {
        // macOS needs a moment to write the report if Waft was opened again straight away.
        try? await Task.sleep(for: .seconds(5))
        let last = preferences.lastCrash
        guard !DebugState.isOn, let crash = await Task.detached(operation: { CrashSummary.latest() }).value, crash.date > last else { return }
        preferences.lastCrash = crash.date
        invitation = .crashed
    }

    func checkForUpdates() async {
        await updates.check()
        if updates.state != .failed { preferences.lastUpdateCheck = .now }
    }

    private func checkForUpdatesDaily() async {
        while !Task.isCancelled, !DebugState.isOn {
            if preferences.checksForUpdates, preferences.lastUpdateCheck.timeIntervalSinceNow < -86_400 { await checkForUpdates() }
            try? await Task.sleep(for: .seconds(3600), tolerance: .seconds(600))
        }
    }
}
