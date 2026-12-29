import AppKit
import UniformTypeIdentifiers
import WaftCore
import WaftStage

/// Opens Waft in a chosen state for screenshots and checks, without taking focus
/// or touching the fans. Debug builds only, for example:
///
///     open -n build/Waft.app --env WAFT_SHOW=inside,smart
///     open -n build/Waft.app --env WAFT_MAC=Mac14,13
///
/// The second shows Waft as it looks on another Mac, with this Mac's temperatures and pretend fans.
/// With WAFT_SIZE=2840x994 its window is that large, also if this Mac's screen is narrower. macOS doesn't let it get higher than the screen.
///
/// Words: inside, inspector, settings, report, prompt, system, smart, manual, max, light, dark,
/// air (draws the fans at full speed), wavers (their speed is never quite the same, as when real ones run), front (draws as often as when Waft is in front), private (hides the computer's name and wallpaper),
/// comparing, gain, same, busier (what a change of fan speed did),
/// untested (as on a Mac nobody has confirmed), problem, crashed, works (the messages for those),
/// hovers (rests on the names inside the Mac, one after another; with rests, only on the first),
/// menubar (no window), menu (the menu's contents in a window), cards (every part's details),
/// small (the smallest window), large (as big as a 16-inch screen), behind (keeps out of your way, under other windows), covered (other windows cover it after four seconds),
/// saving (as in Low Power Mode on a Mac with 8 GB),
/// still (as with Reduce Motion on), switch (changes the fan mode over and over, sometimes in mid-animation),
/// real (behaves as if there were no words, so it does take focus), soon (gives memory back after five seconds, not sixty),
/// modes (picks one after another with the air it brings, every WAFT_BEAT seconds, for films. After WAFT_GAIN=9,2900 has been measured, Max shows it. With flips, it first turns dark),
/// welcome (the first steps; step2, step3 or installer picks one), closes (shuts the window after six seconds) and tour (plays the scene in the README, over and over).
@MainActor enum DebugState {
    #if DEBUG
    private static let words = Set((ProcessInfo.processInfo.environment["WAFT_SHOW"] ?? "").split(separator: ",").map(String.init))
    private static let model = ProcessInfo.processInfo.environment["WAFT_MAC"]
    static let isOn = (!words.isEmpty || model != nil) && !words.contains("real")
    static func shows(_ word: String) -> Bool { words.contains(word) }
    /// How large to open the window, in points.
    static let size: CGSize? = {
        let sides = (ProcessInfo.processInfo.environment["WAFT_SIZE"] ?? "").split(separator: "x").compactMap { Double($0) }
        if sides.count == 2 { return CGSize(width: sides[0], height: sides[1]) }
        return shows("small") ? CGSize(width: 820, height: 600) : shows("large") ? CGSize(width: 1728, height: 1050) : nil
    }()
    /// Keeps the pictures Waft saves of pretend Macs apart from the real one.
    static let variant = (shows("private") ? " private" : "") + (model.map { " " + $0 } ?? "")

    static func shown(_ mac: MacIdentity, _ sensors: [Sensor]) -> (MacIdentity, [Sensor]) {
        var mac = mac
        if shows("private") { mac.computerName = "My Mac" }
        guard let model, let body = MacBodies.body(model: model, marketingName: "") else { return (mac, sensors) }
        mac.modelIdentifier = model
        mac.marketingName = UTType(tag: model, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)?.localizedDescription ?? model
        mac.fanCount = body.fanCount
        mac.colorCode = nil
        return (mac, sensors.filter { $0.group != .battery || body.kind == .laptop })
    }

    /// Whether other windows cover this one by now.
    static private(set) var isCovered = false
    static func cover() async {
        try? await Task.sleep(for: .seconds(4))
        isCovered = true
        NSApp.windows.forEach { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: $0) }
    }

    /// Prints how long after its start Waft got this far.
    static func reached(_ what: String) {
        guard isOn else { return }
        var process = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, path = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&path, 4, &process, &size, nil, 0) == 0 else { return }
        let start = process.kp_proc.p_un.__p_starttime
        print(what, String(format: "%.2f s", Date.now.timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1_000_000))
        fflush(stdout)
    }

    static private(set) var outcome: FanOutcome? = {
        let outcomes: KeyValuePairs<String, FanOutcome> = ["comparing": .comparing(0.4), "gain": .gain(FanGain(cooler: 9, faster: 2900)),
                                                           "same": .same(faster: 2900), "busier": .busier]
        return outcomes.first { shows($0.key) }?.value
    }()

    /// Where the pretend fans are during the tour, from 0 to 1.
    private static var level: Double?

    /// Turns the Mac, looks inside, runs the fans at full speed and goes back to where it began.
    static func tour(_ model: AppModel, _ stage: StageModel) async {
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        func turn(_ dx: Float, _ dy: Float, over seconds: Double) async {
            let steps = Int(seconds * 60)
            for step in 0..<steps where !Task.isCancelled {
                // Starts and ends gently, as a hand does.
                let pace = Float(1 - cos(2 * .pi * (Double(step) + 0.5) / Double(steps))) / Float(steps)
                stage.stage?.orbit(dx: dx * pace, dy: dy * pace)
                stage.sync()
                await wait(1 / 60)
            }
        }
        func run(from start: Double, to end: Double, over seconds: Double) async {
            for step in 1...Int(seconds * 5) where !Task.isCancelled {
                level = start + (end - start) * Double(step) / (seconds * 5)
                await model.tick()
                await wait(0.2)
            }
        }
        await run(from: 0.02, to: 0.02, over: 2)
        while !Task.isCancelled {
            await wait(0.8)
            await turn(-170, 25, over: 1.6)
            await wait(0.2)
            await turn(170, -25, over: 1.4)
            stage.toggleInside()
            await wait(1.8)
            model.select(.max)
            await run(from: 0.02, to: 1, over: 2)
            await wait(1.4)
            model.select(.system)
            await run(from: 1, to: 0.02, over: 1.4)
            stage.toggleInside()
            await wait(1.6)
        }
    }

    /// Rests on one name after another, as a pointer would, and then on none.
    static func hover(_ hover: DetailHover, over stage: StageModel) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1.5))
            let names = stage.labels.filter { $0.group.map(SensorGroup.detailed.contains) == true }.map(\.id)
            for name in names where !Task.isCancelled {
                hover.point(at: name, inside: true)
                if shows("rests") { return }
                try? await Task.sleep(for: .seconds(0.9))
            }
            names.last.map { hover.point(at: $0, inside: false) }
        }
    }

    /// Picks one mode after another with the air it brings, and drags the slider in Manual. For films of the window.
    static func stepModes(_ model: AppModel) async {
        let start = ContinuousClock.now, beat = ProcessInfo.processInfo.environment["WAFT_BEAT"].flatMap(Double.init) ?? 1
        func wait(until seconds: Double) async { try? await Task.sleep(until: start + .seconds(seconds), tolerance: .zero) }
        func run(at air: Double) async {
            level = air
            await model.tick()
        }
        var time = 8.0
        await run(at: 0.04)
        if shows("flips") {
            await wait(until: time + beat)
            Appearance.dark.apply()
            time += beat
        }
        while !Task.isCancelled {
            for mode in [FanMode.system, .smart, .manual, .max] {
                await wait(until: time)
                outcome = nil
                model.select(mode)
                let smart = model.preferences.curve.speed(at: model.hottestCore ?? 60)
                switch mode {
                case .system: await run(at: 0.04)
                case .smart: await run(at: smart)
                case .max:
                    await run(at: 1)
                    let gain = (ProcessInfo.processInfo.environment["WAFT_GAIN"] ?? "").split(separator: ",").compactMap { Double($0) }
                    guard gain.count == 2 else { break }
                    await wait(until: time + 0.6)
                    outcome = .gain(FanGain(cooler: gain[0], faster: gain[1]))
                    await model.tick()
                case .manual:
                    for step in 0...34 {
                        await wait(until: time + 0.4 + 0.022 * Double(step))
                        func eased(_ step: Int) -> Double { smart + (0.85 - smart) * (0.5 - cos(.pi * Double(min(max(step, 0), 20)) / 20) / 2) }
                        model.setManualLevel(eased(step), fan: 0)
                        // Fans take a moment to follow.
                        await run(at: eased(step - 14))
                    }
                }
                time += beat
            }
        }
    }

    static func switchModes(_ model: AppModel) async {
        while !Task.isCancelled {
            for (mode, pause) in [(FanMode.smart, 700), (.manual, 700), (.max, 700), (.system, 700), (.smart, 120), (.system, 120), (.manual, 120), (.smart, 700), (.system, 700)] {
                model.select(mode)
                try? await Task.sleep(for: .milliseconds(pause))
            }
        }
    }

    static func shown(_ fans: [Fan]) -> [Fan] {
        if let level { return fans.map { Fan(id: $0.id, rpm: $0.rpm(atLevel: level), minimum: $0.minimum, maximum: $0.maximum) } }
        var fans = fans
        if let model, let body = MacBodies.body(model: model, marketingName: "") {
            fans = (0..<body.fanCount).map { Fan(id: $0, rpm: 2150 + 40 * Double($0), minimum: 1200, maximum: 4900) }
        }
        if shows("air") { fans = fans.map { Fan(id: $0.id, rpm: $0.maximum, minimum: $0.minimum, maximum: $0.maximum) } }
        return shows("wavers") ? fans.map { Fan(id: $0.id, rpm: $0.rpm + .random(in: -40...40), minimum: $0.minimum, maximum: $0.maximum) } : fans
    }
    #else
    static let isOn = false
    static func shows(_ word: String) -> Bool { false }
    static let size: CGSize? = nil
    static let isCovered = false
    static func cover() async {}
    static func reached(_ what: String) {}
    static let variant = ""
    static let outcome: FanOutcome? = nil
    static func shown(_ mac: MacIdentity, _ sensors: [Sensor]) -> (MacIdentity, [Sensor]) { (mac, sensors) }
    static func shown(_ fans: [Fan]) -> [Fan] { fans }
    static func tour(_ model: AppModel, _ stage: StageModel) async {}
    static func stepModes(_ model: AppModel) async {}
    static func switchModes(_ model: AppModel) async {}
    static func hover(_ hover: DetailHover, over stage: StageModel) async {}
    #endif
}
