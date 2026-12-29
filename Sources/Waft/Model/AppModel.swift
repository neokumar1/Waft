import AppKit
import IOKit.ps
import Observation
import WaftCore
import WaftStage

enum FanMode: String, CaseIterable, Codable, Identifiable {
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
enum FanProblem: String, Codable, Sendable {
    case otherApp, refused, unreachable

    /// - Parameter fans: "fan" or "fans", whichever this Mac has.
    func message(_ fans: String) -> String {
        switch self {
        case .otherApp: "Another app is controlling the \(fans). Set it to automatic or quit it, then try again."
        case .refused: "This Mac didn’t accept the change, so macOS is still in control."
        case .unreachable: "Waft couldn’t reach its fan helper. Reinstall it in Settings."
        }
    }
}

/// Something worth telling the project. Waft offers once and never insists.
enum Invitation: String, Codable { case crashed, helperCrashed, macWorks }

/// What the report window is about. Asking again makes a new report, even about the same thing.
struct ReportRequest: Equatable {
    var kind = ProblemReport.Kind.problem
    var number = 0
}

/// The app's state: readings coming in, fan requests going out.
@MainActor @Observable
final class AppModel {
    /// The time between two readings, and the longer one while nobody is looking and macOS has the fans.
    static let interval: Duration = .seconds(2)
    @ObservationIgnored var idleInterval: Duration = .seconds(5)
    /// How often to read what only the window and the menu show, while neither is open.
    private static let fullInterval: Duration = .seconds(30)

    let preferences: Preferences
    let helper: HelperInstaller
    let details = ComponentDetails()
    let updates = UpdateChecker()
    @ObservationIgnored let events = EventLog()

    private(set) var mac: MacIdentity?
    /// True once there are readings, and it's clear who's in charge of the fans.
    private(set) var isReady: Bool
    /// How the window looked last time, for opening it before anything else is known.
    @ObservationIgnored private(set) var poster: Poster?
    private(set) var body: MacBody?
    private(set) var artwork: MacArtwork?
    private(set) var sensors: [Sensor] = []
    private(set) var temperatures: [FourCC: Double] = [:]
    private(set) var highs: [FourCC: Double] = [:]
    /// Sensors that have read something since Waft opened. The rest belong to parts that are switched off.
    private(set) var awake: Set<FourCC> = []
    private(set) var fans: [Fan] = [] { didSet { updateShownFans() } }
    /// The same, at the speeds to show. See `SteadySpeed`.
    private(set) var shownFans: [Fan] = []
    private(set) var watts: Double?
    private(set) var history = History()
    private(set) var isOnBattery = false
    /// Changes only when the text does, so the menu bar isn't redrawn for nothing.
    private(set) var menuBar = MenuBarReading()
    /// Kept, so that macOS only draws the menu bar item again when it says something new.
    private(set) var menuBarImage = MenuBarReading().image
    /// The same for VoiceOver, with the name and speed of every fan.
    private(set) var menuBarSpoken = "Waft"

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
    /// What the latest change of fan speed did to the temperature, as far as that's clear.
    private(set) var outcome: FanOutcome?
    @ObservationIgnored private var change: FanChange?
    private(set) var invitation: Invitation?
    private(set) var reportRequest = ReportRequest()
    var isShowingFanPrompt = false
    /// The 3D Mac while its window is open, for the menus.
    var stage: StageModel?
    /// Whether the first steps are showing, in the place of the fan control.
    private(set) var isWelcoming: Bool
    /// Manual speed per fan, from 0 (slowest) to 1 (fastest).
    private(set) var manualLevels: [Double] = []

    @ObservationIgnored private let reader: any HardwareReader
    @ObservationIgnored private let client: any FanHelper
    @ObservationIgnored private let alerts = TemperatureAlert()
    @ObservationIgnored private var smoother = FanSmoother()
    @ObservationIgnored private var modeAfterPrompt: FanMode?
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// The wait for the next reading.
    @ObservationIgnored private var nap: Task<Void, Never>?
    @ObservationIgnored private var lastFullReading: ContinuousClock.Instant?
    @ObservationIgnored private let requests = LatestOnly()
    private var windDown: (plan: WindDown, since: ContinuousClock.Instant)?
    @ObservationIgnored private var follower: Task<Void, Never>?
    @ObservationIgnored private var dragUpdate: Task<Void, Never>?
    @ObservationIgnored private var followUntil = ContinuousClock.now
    @ObservationIgnored private var pursuingSince = ContinuousClock.now
    /// How fast the fans were before that.
    @ObservationIgnored private var pursuingFrom: [Double] = []
    @ObservationIgnored private var missedFans = 0
    @ObservationIgnored private var speeds: [SteadySpeed] = []
    /// True while the fans have to go back at once, without slowing down first.
    @ObservationIgnored private var isStopping = false
    /// How many of Waft's own windows are open, without those that others cover.
    @ObservationIgnored private var viewers = 0
    /// While the display sleeps or another account is in front, open windows don't count.
    @ObservationIgnored var isScreenOff = false { didSet { if isScreenOff != oldValue { lookAgain() } } }
    /// Whether another account is in front. It may have a Waft of its own, and there's only one set of fans, so this one leaves them alone.
    @ObservationIgnored var isAway = false {
        didSet {
            guard isAway != oldValue else { return }
            lookAgain()
            Task { await sendFanRequest() }
        }
    }
    /// macOS only says when that changes, and only to a Waft that's already running.
    @ObservationIgnored var isInFront: () -> Bool = { (CGSessionCopyCurrentDictionary() as? [String: Any])?[kCGSessionOnConsoleKey as String] as? Bool != false }
    private var isWatched: Bool { viewers > 0 && !isScreenOff && !isAway }
    @ObservationIgnored private var restart = QuietRestart()
    /// How long nobody may need Waft before a fresh copy takes over, and what opens that one. Tests have their own.
    @ObservationIgnored var quietTime = DebugState.shows("soon") ? .seconds(5) : QuietRestart.wait
    @ObservationIgnored var openFreshCopy: @MainActor (Handover) async -> Bool = { await $0.start() }
    /// How the copy of Waft before this one was running the fans.
    @ObservationIgnored private var inherited: Handover.Fans?
    /// Whether a fresh copy is carrying on from here, so this one leaves the fans to it.
    @ObservationIgnored var hasSuccessor = false
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    /// Tells about the display and the accounts. Tests have one of their own.
    @ObservationIgnored var workspace = NSWorkspace.shared.notificationCenter
    /// Tests turn this one by hand.
    @ObservationIgnored var clock: () -> ContinuousClock.Instant = { .now }
    @ObservationIgnored private var lastTick = ContinuousClock.now
    @ObservationIgnored private var coolSince: ContinuousClock.Instant?

    init(preferences: Preferences = Preferences(), mac: MacIdentity? = nil, body: MacBody? = nil, sensors: [Sensor] = [],
         reader: any HardwareReader = SensorReader(), client: any FanHelper = FanClient(), helper: HelperInstaller = HelperInstaller()) {
        self.preferences = preferences
        self.reader = reader
        self.client = client
        self.helper = helper
        self.mac = mac
        self.body = body
        self.sensors = sensors
        isReady = mac != nil
        isWelcoming = DebugState.isOn ? DebugState.shows("welcome") : !preferences.isWelcomed
    }

    var hasFans: Bool { (mac?.fanCount ?? 0) > 0 }
    /// "fan" on a Mac with only one, for every sentence about them.
    var fansWord: String { mac?.fanCount == 1 ? "fan" : "fans" }
    var hasBattery: Bool { visibleSensors.contains { $0.group == .battery } }
    /// True until someone has confirmed that Waft works on this model.
    var isUnconfirmed: Bool {
        guard let mac else { return false }
        return DebugState.shows("untested") || body?.verified.contains(mac.modelIdentifier) != true
    }
    /// Whether to say so before touching the fans. Once per model is enough.
    var needsNotice: Bool { isUnconfirmed && preferences.acceptedModel != mac?.modelIdentifier }
    var visibleSensors: [Sensor] { watchedSensors.filter { awake.contains($0.key) } }
    /// Everything with a name or a say in the fans. Nobody can do anything with the rest.
    private var watchedSensors: [Sensor] { sensors.filter { $0.isNamed || $0.group != .other } }

    func start(opensWindow: Bool = true) {
        guard loop == nil else { return }
        if Handover.isExpected, let handover = Handover.take() { resume(handover) } else { events.note(.opened) }
        // Waft in the menu bar twice looks odd, so the other one only stays if it has the fans.
        let hasPredecessor = Handover.isExpected, isHolding = ![nil, .system].contains(inherited?.mode)
        if hasPredecessor, !isHolding { AppDelegate.quitOthers() }
        if opensWindow { poster = Poster(file: Poster.file(isDark: NSApp.effectiveAppearance.isDark)) }
        if let mac = poster?.scene.mac { show(mac) }
        noticeScreen()
        Task { await checkForUpdatesDaily() }
        Task { await lookForCrash() }
        loop = Task {
            let found = await reader.identify()
            let (mac, sensors) = DebugState.shown(found.0, found.1)
            self.sensors = sensors
            if mac != self.mac { show(mac) }
            await helper.refresh()
            // Before anyone asks it for the fans.
            if mac.fanCount > 0 { await helper.update(through: client) }
            if mac.fanCount > 0 { events.note(.helper(helper.state)) }
            // It may be busy with the fans for half a minute, and nothing here needs its answer.
            if viewers > 0, helper.state == .installed { Task { await client.wake() } }
            if mac.fanCount > 0, helper.state == .installed, !needsNotice {
                if let inherited {
                    mode = inherited.mode
                    manualLevels = inherited.levels
                    smoother = FanSmoother(level: inherited.smart)
                } else if preferences.smartWasOn {
                    mode = .smart
                    events.note(.chose(.smart))
                }
            }
            if let shown = FanMode.allCases.first(where: { DebugState.shows($0.rawValue) }) { mode = shown }
            if DebugState.shows("prompt") { isShowingFanPrompt = true }
            if DebugState.shows("crashed") { invitation = .crashed }
            if DebugState.shows("works") { invitation = .macWorks; askForReport(.macWorks) }
            if DebugState.shows("problem") { problem = .refused }
            await read()
            // Some Macs take half a minute to let go of their fans. That's when they're hot, so the readings
            // and the alert go on in the meantime.
            Task {
                await sendFanRequest()
                if hasPredecessor, isHolding { AppDelegate.quitOthers() }
            }
            while true {
                await pause()
                guard !Task.isCancelled else { return }
                // Opening a fresh copy can take a while on a busy Mac. The helper would take the fans away from one that keeps quiet for so long.
                Task { await restartIfQuiet() }
                await read()
                // A fresh copy may have the fans by now.
                guard !Task.isCancelled else { return }
                Task { await sendFanRequest() }
            }
        }
    }

    private func show(_ mac: MacIdentity) {
        artwork = MacArtwork(mac: mac)
        body = MacBodies.body(model: mac.modelIdentifier, marketingName: mac.marketingName)
        self.mac = mac
    }

    /// The picture to open the window with. From the second time on it has to be read again.
    func takePoster() -> Poster? {
        defer { poster = nil }
        return poster ?? Poster(file: Poster.file(isDark: NSApp.effectiveAppearance.isDark))
    }

    // MARK: - Reading

    func hottest(_ group: SensorGroup) -> Double? {
        sensors.lazy.filter { $0.group == group }.compactMap { self.temperatures[$0.key] }.max()
    }

    /// What drives the menu bar, the Smart curve and the alert.
    var hottestCore: Double? { [hottest(.cpu), hottest(.gpu)].compactMap { $0 }.max() }

    /// Said next to the CPU's temperatures where they can't be matched to its cores one by one.
    var coreNote: String? {
        guard let cores = mac?.cpuCores, !SensorCatalog.isOnePerCore(sensors) else { return nil }
        let count = visibleSensors.count { $0.group == .cpu }
        return "\(count) \(count == 1 ? "sensor" : "sensors") for \(cores) cores"
    }

    var stageReading: StageReading {
        StageReading(
            temperatures: Dictionary(uniqueKeysWithValues: SensorGroup.allCases.compactMap { group in hottest(group).map { (group, $0) } }),
            fans: fans, watts: watts)
    }

    /// Whether macOS has the fans and keeps them for now, also because Smart leaves them to it.
    private var isWithMacOS: Bool { control == .system && (mode == .system || isAway || mode == .smart && (isResting || isOnBattery)) }

    /// Whether Waft can take it easy: nobody is looking, and nothing depends on the next reading.
    var isIdle: Bool { !isWatched && isWithMacOS && !preferences.alertEnabled }

    /// Until the next reading is due, or someone opens a window.
    private func pause() async {
        let sleep = Task { [isIdle] in
            _ = try? await Task.sleep(for: isIdle ? idleInterval : Self.interval, tolerance: isIdle ? .seconds(1) : .milliseconds(400))
        }
        nap = sleep
        await withTaskCancellationHandler { await sleep.value } onCancel: { sleep.cancel() }
    }

    /// One round of readings, and what the fans should do about them.
    func tick() async {
        await read()
        await sendFanRequest()
    }

    /// While nobody is looking, mostly what the menu bar, the fans and the alert need.
    private func read() async {
        let now = ContinuousClock.now, isFull = isWatched || lastFullReading.map { now - $0 >= Self.fullInterval } ?? true
        if isFull { lastFullReading = now }
        let wanted = watchedSensors.filter { isFull || $0.group == .cpu || $0.group == .gpu }.map(\.key)
        let snapshot = await reader.read(wanted)
        temperatures = isFull ? snapshot.temperatures : temperatures.filter { !wanted.contains($0.key) }.merging(snapshot.temperatures) { $1 }
        let found = Set(snapshot.temperatures.keys)
        if !found.isSubset(of: awake) { awake.formUnion(found) }
        update(DebugState.shown(snapshot.fans))
        watts = snapshot.watts
        for (key, value) in snapshot.temperatures where value > highs[key] ?? 0 { highs[key] = value }
        history.append(Sample(date: .now, cpu: hottest(.cpu), gpu: hottest(.gpu), fanRPM: fans.map(\.rpm), watts: watts))
        updateOutcome()
        if manualLevels.count != fans.count { manualLevels = fans.map(\.level) }
        updateMenuBar()
        alerts.update(temperature: hottestCore, preferences: preferences)
        if !isReady { isReady = true }
    }

    /// A fan can't just disappear, so a reading without one doesn't count. After ten seconds
    /// of those it really can't be read, and then macOS should have it.
    private func update(_ latest: [Fan]) {
        missedFans = latest.count < fans.count ? missedFans + 1 : 0
        if missedFans == 0 || missedFans >= 5 { fans = latest }
    }

    private func updateShownFans() {
        if speeds.count != fans.count { speeds = fans.map { _ in SteadySpeed() } }
        var shown = fans
        for index in fans.indices {
            speeds[index].update(fans[index].rpm)
            shown[index].rpm = speeds[index].rpm
        }
        if shown != shownFans { shownFans = shown }
    }

    private func updateOutcome() {
        // None of these is what anyone chose.
        if control == .protecting || problem != nil || isAway || change?.isOver(at: .now) == true { change = nil }
        // In a film the fans only pretend, so there's nothing to compare.
        let next = (DebugState.shows("modes") ? nil : change).flatMap { outcome?.isResult == true ? outcome : $0.outcome(in: history.samples) } ?? DebugState.outcome
        if next != outcome { outcome = next }
    }

    func updateMenuBar() {
        let temperature = preferences.format(hottestCore)
        // Only two lines fit. Macs with more fans show the fastest.
        let shown = shownFans.count <= 2 ? shownFans : shownFans.max { $0.rpm < $1.rpm }.map { [$0] } ?? []
        let lines = shown.map { fan in
            MenuBarReading.Line(name: shown.count == 2 ? (fan.id == 0 ? "L" : "R") : "", speed: FanNames.speed(fan.rpm))
        }
        // In Celsius that's rare, and a chip around 100 degrees mustn't make the menu bar jump back and forth.
        let degrees = hottestCore.map { preferences.usesFahrenheit ? 100 : $0 } ?? 0
        let hasThreeDigits = degrees >= 99.5 || menuBar.hasThreeDigits && degrees >= 90
        var next = switch preferences.menuBar {
        case .icon: MenuBarReading()
        case .temperature: MenuBarReading(temperature: temperature)
        case .fanSpeed: lines.isEmpty ? MenuBarReading(temperature: temperature) : MenuBarReading(fans: lines)
        case .both: MenuBarReading(temperature: temperature, fans: lines)
        }
        next.hasThreeDigits = hasThreeDigits
        if next != menuBar { (menuBar, menuBarImage) = (next, next.image) }
        let spoken = (["Waft"] + (next.temperature == nil ? [] : [preferences.spoken(hottestCore)])
            + (next.fans.isEmpty ? [] : shownFans.map { "\(FanNames.name($0.id, of: shownFans.count)) \(FanNames.speed($0.rpm))" })).joined(separator: ", ")
        if spoken != menuBarSpoken { menuBarSpoken = spoken }
    }

    private static func readIsOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return type as String == kIOPSBatteryPowerValue
    }

    // MARK: - Fans

    func select(_ newMode: FanMode) {
        // After a problem the mode already is System, and choosing it says that the message was read.
        problem = nil
        helper.forgetFailure()
        guard newMode != mode else { return }
        guard newMode == .system || ["tour", "modes", "switch"].contains(where: DebugState.shows) || (helper.state == .installed && !needsNotice) else {
            modeAfterPrompt = newMode
            isShowingFanPrompt = true
            return
        }
        events.note(.chose(newMode))
        if newMode == .manual {
            manualLevels = fans.map(\.level)
            if preferences.fansLinked { shareLevel() }
        }
        smoother.reset()
        coolSince = nil
        isResting = false
        mode = newMode
        preferences.smartWasOn = newMode == .smart
        applyNow()
    }

    /// Sends the current choice straight away and watches the fans until they get there.
    private func applyNow() {
        change = FanChange(at: .now, after: change)
        outcome = nil
        if pursuing == nil { pursuingFrom = fans.map(\.rpm) }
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
                if latest.count >= fans.count { fans = latest }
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
        // Fans that were nearly there already would look the same if nothing had happened.
        let hasChanged = zip(pursuingFrom, pursuing ?? []).contains { abs($0 - $1) > 500 }
        pursuing = nil
        guard hasChanged, control == .waft else { return }
        events.note(.arrived(seconds: (ContinuousClock.now - pursuingSince) / .seconds(1)))
        guard isUnconfirmed, invitation == nil, preferences.invitedModel != mac?.modelIdentifier else { return }
        preferences.invitedModel = mac?.modelIdentifier
        invitation = .macWorks
    }

    private func noticeScreen() {
        let changes: [(Notification.Name, @MainActor @Sendable (AppModel) -> Void)] = [
            (NSWorkspace.screensDidSleepNotification, { $0.isScreenOff = true }), (NSWorkspace.screensDidWakeNotification, { $0.isScreenOff = false }),
            (NSWorkspace.sessionDidResignActiveNotification, { $0.isAway = true }), (NSWorkspace.sessionDidBecomeActiveNotification, { $0.isAway = false; $0.isScreenOff = false }),
        ]
        for (name, change) in changes {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { change(self) } }
            }
        }
    }

    /// Waft's window or menu opened, so a click may be coming.
    func viewerAppeared() {
        viewers += 1
        if isWatched { look() }
    }

    func viewerDisappeared() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { lookAway() }
    }

    private func lookAgain() { if viewers > 0 { isWatched ? look() : lookAway() } }

    private func look() {
        nap?.cancel()
        details.start()
        guard helper.state == .installed, !DebugState.isOn else { return }
        Task { await client.wake() }
    }

    private func lookAway() {
        details.stop()
        // Not in the middle of a request, which does this by itself if it ends without the fans.
        Task { if control == .system, !requests.isRunning { await hangUpIfUnwatched() } }
    }

    /// Without fans to hold, or anyone about to click, the helper can go.
    private func hangUpIfUnwatched() async {
        if !isWatched { await client.disconnect() }
    }

    func linkFans(_ isLinked: Bool) {
        preferences.fansLinked = isLinked
        guard isLinked else { return }
        shareLevel()
        applyManualLevels()
    }

    /// The fastest fan decides, so one speed for all never leaves the Mac with less air.
    private func shareLevel() {
        if let fastest = manualLevels.max() { manualLevels = manualLevels.map { _ in fastest } }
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
        if helper.state == .installed, problem == .unreachable { problem = nil }
        noteHelper()
    }

    func removeHelper() async {
        select(.system)
        await helper.remove {
            await stopControlling()
            await client.disconnect()
        }
        noteHelper()
    }

    private func noteHelper() {
        if let failure = helper.failure { events.note(.helperFailed(code: failure.code)) }
        events.note(.helper(helper.state))
    }

    /// Hands the fans back before quitting. The helper also does that by itself when Waft hangs
    /// up, so if it takes its time, nobody has to wait for it.
    func shutDown() async {
        loop?.cancel()
        follower?.cancel()
        // The fresh copy has the fans by now. If something went wrong with it, this was the last connection,
        // and then the helper gives them back to macOS.
        guard !hasSuccessor else { return await client.disconnect() }
        let limit = Task {
            try await Task.sleep(for: .seconds(2))
            await client.disconnect()
        }
        await stopControlling()
        limit.cancel()
        await client.disconnect()
    }

    /// Gives the fans back without slowing them down first, and comes back once that's done.
    func stopControlling() async {
        mode = .system
        isStopping = true
        await sendFanRequest()
        await requests.finish()
        isStopping = false
    }

    private func levels() -> [Double]? {
        guard !fans.isEmpty, !isAway else { return nil }
        switch mode {
        case .system: return nil
        case .max: return fans.map { _ in 1 }
        case .manual: return manualLevels
        case .smart:
            isOnBattery = preferences.systemOnBattery && Self.readIsOnBattery()
            if isOnBattery { return nil }
            guard let hottestCore else { return nil }
            let now = clock()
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
            // The pause that's already running may be a long one, from when macOS had the fans.
            if control == .system { nap?.cancel() }
            control = reply ?? .system
        case .otherApp:
            await fallBack(.otherApp)
        case .refused:
            await fallBack(.refused)
        case .system, nil:
            await fallBack(.unreachable)
        }
    }

    /// Slows the fans before giving them back, so they don't stop dead.
    private func slowDown() async {
        // Smart has already had them at their slowest for a while.
        guard !isResting, !isStopping, !isAway, control != .asleep else { return await letGo() }
        let current = windDown ?? (WindDown(from: fans.map(\.level)), clock())
        if windDown == nil {
            windDown = current
            pursuing = nil
            followFans()
        }
        let elapsed = (clock() - current.since) / .seconds(1)
        guard let levels = current.plan.levels(after: elapsed, temperature: hottestCore),
              await client.setSpeeds(zip(fans, levels).map { $0.rpm(atLevel: $1) }) == .waft
        else { return await letGo() }
    }

    private func letGo() async {
        // Another account may have them by now. Hanging up gives them back only if nobody else is asking for them.
        if !isAway { await client.release() }
        windDown = nil
        control = .system
        await hangUpIfUnwatched()
    }

    /// App Nap would slow the regular messages that tell the helper Waft is still running.
    private func updateActivity() {
        if control != .system, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Fan control")
        } else if control == .system, let running = activity {
            ProcessInfo.processInfo.endActivity(running)
            activity = nil
        }
    }

    private func fallBack(_ reason: FanProblem) async {
        events.note(.problem(reason))
        mode = .system
        control = .system
        pursuing = nil
        windDown = nil
        problem = reason
        await hangUpIfUnwatched()
    }

    // MARK: - Giving back memory

    func windowOpened() { restart.windowOpened() }

    /// Whether nobody would notice if a fresh copy of Waft took over now.
    var isQuiet: Bool {
        // The fans have to be where they should be: with macOS, or held steady by Waft.
        let isSteady = isWithMacOS || control == .waft && mode != .system
        return preferences.staysInMenuBar && isSteady && pursuing == nil && !isTakingOver && !isWindingDown && !requests.isRunning && viewers == 0 && !isShowingFanPrompt && !isWelcoming && !helper.isWorking && !alerts.isWatching
    }

    var handover: Handover {
        Handover(samples: history.samples, highs: Dictionary(uniqueKeysWithValues: highs.map { ($0.key.raw, $0.value) }),
                 events: events.entries, newer: updates.newer?.description, fans: .init(mode: mode, levels: manualLevels, smart: smoother.level), change: change,
                 problem: problem, invitation: invitation, isAway: isAway, wasInFront: isInFront())
    }

    func resume(_ handover: Handover) {
        handover.samples.forEach { history.append($0) }
        highs = Dictionary(uniqueKeysWithValues: handover.highs.map { (FourCC(raw: $0.key), $0.value) })
        awake = Set(highs.keys)
        events.resume(handover.events)
        updates.resume(handover.newer)
        inherited = handover.fans
        // Smart goes on from its last step, however long this copy took to open. Otherwise the fans would dip while the chip warms up.
        if let last = handover.samples.last { lastTick = clock() - .seconds(max(0, -last.date.timeIntervalSinceNow)) }
        change = handover.change
        (problem, invitation) = (handover.problem, handover.invitation)
        // The account may have come back in the meantime, or left while this copy couldn't hear of it yet.
        isAway = (handover.isAway == true || handover.wasInFront == true) && !isInFront()
    }

    private func restartIfQuiet() async {
        guard !DebugState.isOn, !InstallerCleanup.isRunningFromInstaller, restart.isDue(isQuiet: isQuiet && !AppDelegate.hasWindows, after: quietTime) else { return }
        restart.tried()
        // Already now, because the fresh copy may ask this one to quit before macOS says that it's open.
        hasSuccessor = true
        hasSuccessor = await openFreshCopy(handover)
    }

    // MARK: - First steps

    func welcome() { isWelcoming = true }

    /// Done, skipped, or the window was closed.
    func finishWelcome() {
        isWelcoming = false
        // The copy that's in Applications will be the first to be really used.
        if !InstallerCleanup.isRunningFromInstaller { preferences.isWelcomed = true }
        Task { await InstallerCleanup.offer(preferences) }
    }

    // MARK: - Reports and updates

    func askForReport(_ kind: ProblemReport.Kind) { reportRequest = ReportRequest(kind: kind, number: reportRequest.number + 1) }

    /// What there is to share at this moment. Nil until the first reading, which would
    /// otherwise look like a Mac whose fans and sensors can't be read.
    func report() async -> ProblemReport? {
        guard let mac, !history.samples.isEmpty else { return nil }
        let kind = reportRequest.kind
        let crash = kind == .problem ? await Task.detached { CrashSummary.latest() }.value : nil
        return ProblemReport(kind: kind, mac: mac, mode: mode, control: control, helper: helper.state, fans: fans,
                             sensors: sensors, temperatures: temperatures, events: events.entries, crash: crash)
    }

    func dismissInvitation() { invitation = nil }

    private func lookForCrash() async {
        // macOS needs a moment to write the report if Waft was opened again straight away.
        try? await Task.sleep(for: .seconds(5))
        let last = preferences.lastCrash
        guard !DebugState.isOn, let crash = await Task.detached(operation: { CrashSummary.latest() }).value, crash.date > last else { return }
        preferences.lastCrash = crash.date
        invitation = crash.process == HelperInfo.label ? .helperCrashed : .crashed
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
