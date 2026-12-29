import SwiftUI
import UserNotifications
import WaftCore

@main
struct WaftApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Waft", id: "main") {
            MainView()
                .environment(model)
                .frame(minWidth: 820, minHeight: 600)
                // Unless someone wants it otherwise, Waft is in the Dock only while this window is open.
                .onAppear {
                    if DebugState.shows("behind") { NSApp.windows.forEach { $0.level = .init(rawValue: NSWindow.Level.normal.rawValue - 1) } }
                    // macOS opens no window larger than the screen by itself.
                    if let size = DebugState.size { NSApp.windows.first { $0.identifier?.rawValue == "main" }?.setContentSize(size) }
                    guard !DebugState.isOn else { return }
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate()
                }
                .onDisappear { if model.preferences.staysInMenuBar { NSApp.setActivationPolicy(.accessory) } }
        }
        .defaultSize(DebugState.size ?? CGSize(width: 1080, height: 740))
        .windowToolbarStyle(.unified(showsTitle: false))
        // Waft decides when to open its window, so logging in never brings it up.
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands { WaftCommands(model: model) }

        Window("Report", id: ReportView.window) {
            ReportView().environment(model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            MenuBarLabel(delegate: delegate).environment(model)
        }
        .menuBarExtraStyle(.window)

        #if DEBUG
        // The menu's contents in a plain window, because menus can't be captured in the background.
        Window("Menu", id: "menu") {
            MenuBarView().environment(model).task { if DebugState.shows("switch") { await DebugState.switchModes(model) } }
        }
            .windowResizability(.contentSize)
            .defaultLaunchBehavior(.suppressed)
            .restorationBehavior(.disabled)
        Window("Cards", id: "cards") { Cards().environment(model) }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        #endif

        Settings {
            SettingsView().environment(model)
        }
    }
}

#if DEBUG
/// Every card, and the menu bar item at its widest and narrowest. In a view of its own, because the app
/// would otherwise follow what the item says, and all its windows with it.
private struct Cards: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading) {
            Image(nsImage: model.menuBar.image)
            Image(nsImage: MenuBarReading(temperature: "121°", fans: [.init(name: "L", speed: "5,350 rpm"), .init(name: "R", speed: "5,780 rpm")]).image)
            Image(nsImage: MenuBarReading(temperature: "38°", fans: [.init(name: "L", speed: "Off"), .init(name: "R", speed: "Off")]).image)
            Image(nsImage: MenuBarReading(temperature: "38°", fans: [.init(name: "", speed: "4,900 rpm")]).image)
            HStack(alignment: .top) { ForEach(SensorGroup.detailed) { ComponentCard(group: $0) } }
        }
        .onAppear { model.viewerAppeared() }
    }
}
#endif

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var model: AppModel?
    var openMain: (() -> Void)?
    private var launchedAtLogin = false

    /// Whether opening Waft brings up its window. Waft in the menu bar never does so by itself, except to say hello.
    nonisolated static func opensWindow(atLogin: Bool, staysInMenuBar: Bool, isWelcomed: Bool, isContinued: Bool = false) -> Bool {
        !atLogin && !isContinued && (!staysInMenuBar || !isWelcomed)
    }

    func opensWindow(_ preferences: Preferences) -> Bool {
        InstallerCleanup.isRunningFromInstaller || Self.opensWindow(
            atLogin: launchedAtLogin, staysInMenuBar: preferences.staysInMenuBar, isWelcomed: preferences.isWelcomed, isContinued: Handover.isExpected)
    }

    /// Any window or question, also one in the Dock. The item in the menu bar has a window of its own, which doesn't count.
    static var hasWindows: Bool { NSApp.isHidden || NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && $0.level != .statusBar } }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAtLogin = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        // Info.plist starts Waft without a Dock icon, so none flashes by when only the menu bar item is wanted.
        if !DebugState.isOn, UserDefaults.standard.object(forKey: "staysInMenuBar") as? Bool == false { NSApp.setActivationPolicy(.regular) }
        TemperatureAlert.center?.delegate = self
    }

    /// The one that was opened last takes over. Waft in its installer and Waft in Applications
    /// would otherwise both sit in the menu bar and argue about the fans.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // A copy that carries on for another takes hold of the fans first. See `AppModel.start`.
        if !Handover.isExpected { Self.quitOthers() }
    }

    static func quitOthers() {
        guard !DebugState.isOn, let id = Bundle.main.bundleIdentifier else { return }
        for other in NSRunningApplication.runningApplications(withBundleIdentifier: id) where other != .current { other.terminate() }
    }

    /// Without this, macOS keeps quiet about a hot Mac while Waft is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Someone clicked it, so they want to see more.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { openMain?() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openMain?() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        Task {
            await model.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct WaftCommands: Commands {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            // Settings shows the answer.
            Button("Check for Updates…") {
                openSettings()
                Task { await model.checkForUpdates() }
            }
        }
        CommandGroup(replacing: .newItem) {}
        CommandGroup(replacing: .saveItem) {
            Button("Export History…", systemImage: "square.and.arrow.up") { HistoryExport.run(model.history) }
                .keyboardShortcut("e")
                // Not the history itself, or every reading would build the menus again.
                .disabled(!model.isReady)
        }
        // Nothing to choose on a Mac without fans.
        if model.mac?.fanCount != 0 {
            CommandMenu(model.mac?.fanCount == 1 ? "Fan" : "Fans") {
                ForEach(Array(FanMode.allCases.enumerated()), id: \.element) { index, mode in
                    Toggle(mode.title, isOn: Binding(get: { model.mode == mode }, set: { _ in model.select(mode) }))
                        .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
                .disabled(!model.isReady)
            }
        }
        CommandGroup(before: .toolbar) {
            Button(model.stage?.insideTitle ?? "Look Inside") { model.stage?.toggleInside() }
                .keyboardShortcut("i")
                .disabled(model.stage?.canLookInside != true)
            Button(model.preferences.showsTemperatures ? "Hide Temperatures" : "Show Temperatures") { model.preferences.showsTemperatures.toggle() }
                .keyboardShortcut("i", modifiers: [.control, .command])
        }
        // Everything is explained where it's used, so there's no separate help book.
        CommandGroup(replacing: .help) {
            Button("Welcome to Waft") {
                model.welcome()
                openWindow(id: "main")
            }
            ReportButton().environment(model)
            Button("Waft on GitHub") { openURL(Project.page) }
        }
    }
}
