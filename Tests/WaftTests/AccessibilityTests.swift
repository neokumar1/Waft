import AppKit
import ApplicationServices
import SwiftUI
import Testing
import WaftCore
import WaftStage
@testable import Waft

/// This Mac's own temperatures with pretend fans, because some Macs, such as GitHub's, have none.
private struct WithFans: HardwareReader {
    var count = 2
    let real = SensorReader()
    func identify() async -> (mac: MacIdentity, sensors: [Sensor]) { await real.identify() }
    func readFans() async -> [Fan] { (0..<count).map { Fan(id: $0, rpm: 2000, minimum: 1500, maximum: 5500) } }
    func read(_ keys: [FourCC]) async -> Snapshot {
        var snapshot = await real.read(keys)
        snapshot.fans = await readFans()
        return snapshot
    }
}

/// Reads and works Waft's screens the way VoiceOver does, through the system's own interface for it.
/// A process may always do this with its own windows, so it needs no permission.
@MainActor @Suite(.serialized) struct AccessibilityTests {
    /// Something VoiceOver can stop at.
    private struct Stop {
        var element: AXUIElement
        var role = "", name = "", value = ""
    }

    private static let controls: Set = ["AXButton", "AXCheckBox", "AXLink", "AXPopUpButton", "AXRadioButton", "AXRadioGroup", "AXSlider", "AXTextField", "AXImage", "AXUnknown"]

    private func get(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func text(_ element: AXUIElement, _ names: String...) -> String {
        names.lazy.compactMap { self.get(element, $0) as? String }.first { !$0.isEmpty } ?? ""
    }

    private func stops(_ element: AXUIElement, depth: Int = 0) -> [Stop] {
        var stop = Stop(element: element, role: text(element, "AXRole"), name: text(element, "AXDescription", "AXTitle"),
                        value: text(element, "AXValueDescription", "AXValue"))
        // The arrows of a scroll bar are macOS's own.
        guard depth < 40, stop.role != "AXScrollBar" else { return [] }
        // Controls in a form are named by the words beside them.
        if stop.name.isEmpty, let title = get(element, "AXTitleUIElement") { stop.name = text(title as! AXUIElement, "AXValue", "AXDescription", "AXTitle") }
        return [stop] + (get(element, "AXChildren") as? [AXUIElement] ?? []).flatMap { stops($0, depth: depth + 1) }
    }

    /// Lets both the window system and Waft's own tasks get on with their work.
    private func wait(_ time: Duration) async throws {
        let end = ContinuousClock.now + time
        while .now < end {
            turnRunLoop()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func turnRunLoop() { RunLoop.main.run(until: .now + 0.01) }

    /// Some actions stop the run loop they're in. Without one of their own, that would be the
    /// one running the tests, which would end early and look as if they had all passed.
    private func perform(_ action: String, on stop: Stop) {
        nonisolated(unsafe) let element = stop.element
        nonisolated(unsafe) var isDone = false
        RunLoop.main.perform {
            AXUIElementPerformAction(element, action as CFString)
            isDone = true
        }
        while !isDone { turnRunLoop() }
    }

    /// Without a running app, the system has nobody to ask, and windows have nowhere to be. Once is enough, whatever has
    /// used `NSApplication.shared` before: that makes an app, but doesn't launch it.
    static func startApp() { app }
    private static let app: Void = {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.finishLaunching()
    }()

    /// Shows a view in a window behind everything else for as long as `use` runs.
    private func show(_ view: some View, size: CGSize = CGSize(width: 900, height: 900), use: @MainActor (AXUIElement) async throws -> Void) async throws {
        Self.startApp()
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let id = UUID().uuidString
        window.setAccessibilityIdentifier(id)
        window.contentView = NSHostingView(rootView: view)
        window.orderBack(nil)
        defer { window.close() }
        try await wait(.milliseconds(300))
        let windows = get(AXUIElementCreateApplication(getpid()), "AXWindows") as? [AXUIElement] ?? []
        try await use(try #require(windows.first { text($0, "AXIdentifier") == id }, "macOS hides every window while the screen is locked, so unlock it for these tests"))
    }

    private func model(_ settings: TemporarySettings, fans: Int = 2, helper: HelperInstaller = HelperInstaller()) async -> AppModel {
        var (mac, sensors) = await SensorReader().identify()
        mac.fanCount = fans
        let model = AppModel(preferences: Preferences(defaults: settings.defaults), mac: mac,
                             body: MacBodies.body(model: "MacBookPro18,2", marketingName: mac.marketingName), sensors: sensors, reader: WithFans(count: fans), helper: helper)
        await model.tick()
        return model
    }

    /// The first steps, the question about permission, the fan control, Settings and the report, on Macs with no fan, one and two.
    @Test(arguments: [0, 1, 2]) func everySentenceCountsTheFansRight(fans: Int) async throws {
        let settings = try TemporarySettings(), model = await model(settings, fans: fans, helper: HelperInstaller(state: .missing))
        defer { settings.remove() }
        var said: [String] = []
        func read(_ window: AXUIElement) { said += stops(window).flatMap { [$0.name, $0.value, text($0.element, "AXPlaceholderValue")] }.filter { !$0.isEmpty } }
        try await show(WelcomeCard(stage: StageModel()).environment(model)) { window in
            read(window)
            for button in fans > 0 ? ["Continue", "Later"] : ["Continue"] {
                perform("AXPress", on: try #require(stops(window).first { $0.role == "AXButton" && $0.name == button }, "there's no \(button)"))
                try await wait(.milliseconds(600))
                read(window)
            }
            #expect(stops(window).contains { $0.name == "Done" }, "that wasn't the last step")
        }
        if fans > 0 {
            try await show(FanPrompt().environment(model)) { read($0) }
            try await show(FanBar().environment(model)) { read($0) }
            for event in [Event.fans(.waft), .arrived(seconds: 4), .problem(.otherApp), .problem(.refused), .problem(.unreachable)] { model.events.note(event) }
        }
        model.preferences.menuBar = .both
        try await show(SettingsView().environment(model)) { window in
            read(window)
            #expect(stops(window).contains { $0.role == "AXPopUpButton" && $0.value == (fans > 0 ? "Temperature and fan speed" : "Temperature") }, "nothing is chosen for the menu bar")
        }
        model.askForReport(.macWorks)
        if fans > 0 { try await show(ReportView().environment(model)) { read($0) } }
        said += [FanProblem.otherApp, .refused, .unreachable].map { $0.message(model.fansWord) }.filter { _ in fans > 0 }

        let everything = said.joined(separator: "\n")
        #expect(everything.contains("Meet your Mac") && everything.contains("Make it yours") && everything.contains("Notify me"))
        switch fans {
        case 0:
            #expect(everything.contains("It has no fan to control"))
            #expect(everything.matches(of: /(?i)\bfans?\b/).count == everything.matches(of: /no fan to control/).count, "\(everything)")
        case 1:
            #expect(everything.contains("Control the fan yourself?") && everything.contains("Allow Waft to control the fan?"))
            #expect(everything.contains("Reached the speed"), "the report isn't there")
            #expect(!everything.contains(/(?i)\bfans\b/), "\(everything)")
        default:
            #expect(everything.contains("Control the fans yourself?") && everything.contains("the left fan"))
            #expect(!everything.contains(/\bthe fan\b(?! helper)/), "\(everything)")
        }
    }

    @Test func everyControlHasASpokenName() async throws {
        let settings = try TemporarySettings(), model = await model(settings)
        defer { settings.remove() }
        let screens: [(name: String, view: AnyView)] = [
            ("curve", AnyView(CurveEditor())), ("manual", AnyView(ManualSliders())), ("menu", AnyView(MenuBarView())),
            ("sidebar", AnyView(SensorInspector(stage: StageModel()))), ("settings", AnyView(SettingsView())),
            ("report", AnyView(ReportView())), ("prompt", AnyView(FanPrompt())),
            ("cards", AnyView(HStack { ForEach(SensorGroup.detailed) { ComponentCard(group: $0) } })),
        ]
        for (name, view) in screens {
            try await show(view.environment(model)) { window in
                let stops = stops(window)
                #expect(stops.count > 3, "\(name) is empty")
                for stop in stops where Self.controls.contains(stop.role) { #expect(!stop.name.isEmpty, "\(name): \(stop.role) \(stop.value) has no name") }
            }
        }
    }

    @Test func theFirstStepsWorkWithVoiceOver() async throws {
        let settings = try TemporarySettings(), model = await model(settings)
        defer { settings.remove() }
        #expect(model.isWelcoming)
        try await show(WelcomeCard(stage: StageModel()).environment(model)) { window in
            for (step, next) in [("Step 1 of 3", ["Continue"]), ("Step 2 of 3", ["Later", "Continue"]), ("Step 3 of 3", ["Done"])] {
                let stops = stops(window)
                #expect(stops.contains { $0.name == step }, "\(step) isn't announced")
                for stop in stops where Self.controls.contains(stop.role) { #expect(!stop.name.isEmpty, "\(step): \(stop.role) \(stop.value) has no name") }
                // Only the step that shows can be reached.
                #expect(stops.contains { $0.name == "Look Inside" } == (step == "Step 1 of 3"))
                perform("AXPress", on: try #require(stops.first { $0.role == "AXButton" && next.contains($0.name) }))
                try await wait(.milliseconds(700))
            }
        }
        #expect(!model.isWelcoming)
        #expect(model.preferences.isWelcomed)
    }

    @Test func theCurveCanBeChangedWithVoiceOver() async throws {
        let settings = try TemporarySettings(), model = await model(settings)
        defer { settings.remove() }
        try await show(CurveEditor().environment(model)) { window in
            let sliders = stops(window).filter { $0.role == "AXSlider" }
            #expect(sliders.map(\.name) == (1...3).flatMap { ["Point \($0) temperature", "Point \($0) fan speed"] })
            let before = model.preferences.curve.points[1]
            perform("AXIncrement", on: sliders[2])
            perform("AXIncrement", on: sliders[3])
            try await wait(.milliseconds(100))
            let after = model.preferences.curve.points[1]
            #expect(after.temperature > before.temperature && after.speed > before.speed)
        }
    }

    @Test func theCaseOpensWithVoiceOver() async throws {
        let settings = try TemporarySettings(), model = await model(settings)
        defer { settings.remove() }
        model.finishWelcome()
        try await show(MainView().environment(model), size: CGSize(width: 1080, height: 740)) { window in
            var button: Stop?
            // The 3D Mac takes a while to build when a slow machine runs every test at once.
            for _ in 0..<300 where button == nil {
                try await wait(.milliseconds(200))
                button = stops(window).first { $0.role == "AXButton" && $0.name == "Look Inside" }
            }
            perform("AXPress", on: try #require(button))
            try await wait(.milliseconds(200))
            let stops = stops(window)
            #expect(stops.contains { $0.role == "AXButton" && $0.name == "Close Case" })
            for stop in stops where Self.controls.contains(stop.role) { #expect(!stop.name.isEmpty, "\(stop.role) \(stop.value) has no name") }
        }
    }

    @Test func partsInsideAreSpoken() async throws {
        Self.startApp()
        let settings = try TemporarySettings(), model = await model(settings), stage = StageModel(), size = CGSize(width: 1080, height: 740)
        defer { settings.remove() }
        await stage.load(body: try #require(model.body), finish: .matching(artwork: nil), mac: try #require(model.mac))
        stage.fit(StageRoom(size: size, header: CGRect(x: 24, y: 60, width: 350, height: 66), coveredBottom: 130))
        stage.toggleInside()
        for _ in 0..<150 { _ = stage.stage?.step(1 / 30) }
        stage.updateLabels(size: size)
        try await show(StageLabels(stage: stage, width: size.width).environment(model), size: size) { window in
            let parts = stops(window).filter { $0.role == "AXButton" }
            #expect(parts.count >= 5 && parts.allSatisfy { !$0.name.isEmpty })
            #expect(parts.contains { $0.name.hasPrefix("CPU, ") })
        }
    }
}
