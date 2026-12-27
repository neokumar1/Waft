import SwiftUI
import WaftCore

struct MenuBarLabel: View {
    let delegate: AppDelegate
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        HStack(spacing: 4) {
            if model.menuBarText.isEmpty { Image(systemName: "fan") } else { Text(model.menuBarText).monospacedDigit() }
        }
        .accessibilityLabel("Waft \(model.menuBarText)")
        .task {
            // The menu bar item is always there, so it's what starts the app.
            delegate.model = model
            delegate.openMain = { openWindow(id: "main") }
            model.start()
            if !delegate.launchedAtLogin, !DebugState.shows("menubar") { openWindow(id: "main") }
            if DebugState.shows("settings") { openSettings() }
            if DebugState.shows("closes") {
                try? await Task.sleep(for: .seconds(6))
                dismissWindow(id: "main")
            }
        }
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 6) {
                ForEach([SensorGroup.cpu, .gpu, .memory, .battery]) { group in
                    if let value = model.hottest(group) { row(group.title, model.preferences.format(value)) }
                }
                ForEach(model.fans) { row(FanNames.name($0.id, of: model.fans.count), FanNames.speed($0.rpm)) }
            }
            if model.hasFans {
                Divider()
                FanModePicker()
                FanStatusText().font(.callout).frame(maxWidth: .infinity)
            }
            Divider()
            HStack {
                Button("Open Waft") { open { openWindow(id: "main") } }
                Spacer()
                Button("Settings", systemImage: "gearshape") { open { openSettings() } }.labelStyle(.iconOnly).help("Settings")
                Button("Quit", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly).help("Quit Waft")
            }
        }
        .padding(16)
        .frame(width: 290)
        // The permission sheet belongs to the main window.
        .onChange(of: model.isShowingHelperPrompt) { _, isShowing in
            if isShowing { open { openWindow(id: "main") } }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func open(_ action: () -> Void) {
        dismiss()
        action()
        NSApp.activate()
    }
}
