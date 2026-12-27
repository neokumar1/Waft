import ServiceManagement
import SwiftUI
import WaftCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var notificationsBlocked = false

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section {
                Toggle("Open at login", isOn: $opensAtLogin)
                    .onChange(of: opensAtLogin) { _, isOn in setLogin(isOn) }
                if let loginError { Text(loginError).foregroundStyle(.secondary) }
                Picker("Appearance", selection: $preferences.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                Picker("Temperature", selection: $preferences.usesFahrenheit) {
                    Text("Celsius").tag(false)
                    Text("Fahrenheit").tag(true)
                }
                Picker("Show in menu bar", selection: $preferences.menuBar) {
                    ForEach(MenuBarContent.allCases) { Text($0.title).tag($0) }
                }
            }
            Section {
                Toggle("Notify me when this Mac runs hot", isOn: $preferences.alertEnabled)
                    .onChange(of: preferences.alertEnabled) { _, isOn in if isOn { requestNotifications() } }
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
                if notificationsBlocked { Text("Allow notifications for Waft in System Settings.").foregroundStyle(.secondary) }
            }
            if model.hasFans {
                Section {
                    LabeledContent("Fan helper") {
                        switch model.helper.state {
                        case .installed: Button("Remove…") { Task { await model.removeHelper() } }
                        case .outdated: Button("Update…") { Task { await model.helper.install() } }
                        case .missing, .unknown: Button("Install…") { Task { await model.helper.install() } }
                        }
                    }
                    .disabled(model.helper.isWorking)
                } footer: {
                    Text(model.helper.error ?? helperNote).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: preferences.menuBar) { model.updateMenuBar() }
        .onChange(of: preferences.usesFahrenheit) { model.updateMenuBar() }
        .task { await model.helper.refresh() }
    }

    private var helperNote: String {
        switch model.helper.state {
        case .installed: "Installed. It runs only while Waft is controlling the fans."
        case .outdated: "Waft has changed since the helper was installed, so it needs your permission again."
        case .missing, .unknown: "Needed to change fan speeds. Temperatures work without it."
        }
    }

    private func setLogin(_ isOn: Bool) {
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "macOS didn’t allow this. Move Waft to the Applications folder and try again."
        }
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func requestNotifications() {
        Task {
            let isAllowed = await TemperatureAlert.requestPermission()
            notificationsBlocked = !isAllowed
        }
    }
}
