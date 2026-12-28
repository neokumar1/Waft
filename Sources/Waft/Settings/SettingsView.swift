import ServiceManagement
import SwiftUI
import WaftCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var notificationsBlocked = false

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section {
                MenuBarToggle()
                MenuBarPicker()
                LoginToggle()
                Picker("Appearance", selection: $preferences.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                Picker("Temperature", selection: $preferences.usesFahrenheit) {
                    Text("Celsius").tag(false)
                    Text("Fahrenheit").tag(true)
                }
            }
            Section {
                Toggle("Notify me when this Mac runs hot", isOn: $preferences.alertEnabled)
                    .onChange(of: preferences.alertEnabled) { Task { await checkNotifications() } }
                if preferences.alertEnabled {
                    LabeledContent("Above") {
                        Stepper(preferences.format(preferences.alertTemperature), value: $preferences.alertTemperature, in: 60...105, step: 5).monospacedDigit()
                    }
                    Picker("For at least", selection: $preferences.alertSeconds) {
                        ForEach([10, 30, 60, 300], id: \.self) { seconds in
                            Text(Duration.seconds(seconds).formatted(.units(width: .wide))).tag(seconds)
                        }
                    }
                }
                if notificationsBlocked {
                    LabeledContent { Button("Open System Settings…") { openURL(Self.notificationSettings) } } label: { note("Allow notifications for Waft first.") }
                }
            }
            if model.hasFans {
                Section {
                    LabeledContent("Fan helper") {
                        switch model.helper.state {
                        case .installed where model.problem == .unreachable: Button("Reinstall…") { Task { await model.installHelper() } }
                        case .installed: Button("Remove…") { Task { await model.removeHelper() } }
                        case .outdated: Button("Update…") { Task { await model.installHelper() } }
                        case .missing, .unknown: Button("Install…") { Task { await model.installHelper() } }
                        }
                    }
                    .disabled(model.helper.isWorking)
                } footer: {
                    Text(model.helper.failure?.message ?? helperNote).foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent("Waft \(Project.version)") {
                    switch model.updates.state {
                    case .checking: ProgressView().controlSize(.small)
                    case .available(let version): Link("Download \(version.description)…", destination: Project.downloads)
                    case .unknown, .current, .failed: Button("Check for Updates") { Task { await model.checkForUpdates() } }
                    }
                }
                Toggle("Check once a day", isOn: $preferences.checksForUpdates)
                    .onChange(of: preferences.checksForUpdates) { _, isOn in if isOn { Task { await model.checkForUpdates() } } }
            } footer: {
                Text(updateNote).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Something not working?") { ReportButton() }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: preferences.usesFahrenheit) { model.updateMenuBar() }
        .task { await model.helper.refresh() }
        .task { await checkNotifications() }
        // Someone may just have changed something in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkNotifications() }
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View { Text(text).foregroundStyle(.secondary) }

    private var updateNote: String {
        switch model.updates.state {
        case .unknown, .checking: "Waft asks GitHub for the newest version number and sends nothing about you or this Mac."
        case .current: "This is the newest version."
        case .available: "A newer version is ready to download. Quit Waft, drag the new one to your Applications folder and choose Replace."
        case .failed: "Waft couldn’t get an answer from GitHub. Check your internet connection and try again."
        }
    }

    private var helperNote: String {
        switch model.helper.state {
        case .installed: "Installed. It stops by itself when Waft doesn’t need it."
        case .outdated: "Waft has changed since the helper was installed, so it needs your permission again."
        case .missing, .unknown: "Needed to control the \(model.fansWord). Temperatures work without it."
        }
    }

    /// Asks the first time. After that, macOS answers by itself.
    private func checkNotifications() async {
        let isWanted = model.preferences.alertEnabled
        notificationsBlocked = isWanted ? await !TemperatureAlert.requestPermission() : false
    }

    private static let notificationSettings = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
}

struct MenuBarPicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Picker("Show in menu bar", selection: Binding(get: { model.preferences.menuBar.shown(hasFans: model.hasFans) }, set: { model.preferences.menuBar = $0 })) {
            ForEach(MenuBarContent.choices(hasFans: model.hasFans)) { Text($0.title).tag($0) }
        }
        .onChange(of: model.preferences.menuBar) { model.updateMenuBar() }
    }
}

struct MenuBarToggle: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Toggle(isOn: Bindable(model.preferences).staysInMenuBar) {
            Text("Keep Waft in the menu bar")
            Text(model.preferences.staysInMenuBar
                 ? "Opening Waft shows only the menu bar item. The window opens from there."
                 : "Opening Waft shows your Mac in 3D, and Waft stays in the Dock.")
        }
    }
}

struct LoginToggle: View {
    @State private var login = SMAppService.mainApp.status
    @State private var hasFailed = false

    var body: some View {
        Toggle("Open at login", isOn: Binding(get: { login == .enabled || login == .requiresApproval }, set: { set($0) }))
            // Someone may just have changed it in System Settings.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login = SMAppService.mainApp.status }
        if login == .requiresApproval {
            LabeledContent {
                Button("Open System Settings…") { SMAppService.openSystemSettingsLoginItems() }
            } label: {
                Text("Turn on Waft under Login Items first.").foregroundStyle(.secondary)
            }
        } else if hasFailed {
            Text("macOS didn’t allow this. Move Waft to the Applications folder and try again.").foregroundStyle(.secondary)
        }
    }

    private func set(_ isOn: Bool) {
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            hasFailed = false
        } catch {
            hasFailed = true
        }
        login = SMAppService.mainApp.status
    }
}
