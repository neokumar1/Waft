import SwiftUI
import WaftCore
import WaftStage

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
            if DebugState.shows("menu") { openWindow(id: "menu") }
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
            if model.hasFans {
                VStack(spacing: 8) {
                    FanModePicker()
                    FanStatusText().font(.callout)
                }
                .frame(maxWidth: .infinity)
                if model.mode == .manual { ManualSliders() }
                VStack(spacing: 7) {
                    ForEach(model.fans) { fan in
                        MeterRow(name: FanNames.name(fan.id, of: model.fans.count), value: FanNames.speed(fan.rpm),
                                 amount: fan.maximum > 0 ? fan.rpm / fan.maximum : 0, color: .accentColor)
                    }
                }
                Divider()
            }
            VStack(spacing: 7) {
                ForEach([SensorGroup.cpu, .gpu, .memory, .storage, .battery]) { group in
                    if let value = model.hottest(group) {
                        // From a cool room to the point where macOS slows the chip.
                        MeterRow(name: group.title, value: model.preferences.format(value),
                                 amount: (value - 20) / 85, color: Thermal.color(value))
                    }
                }
            }
            Divider()
            HistoryChart(isCompact: true)
            Divider()
            HStack(spacing: 8) {
                if let watts = model.watts {
                    Label("\(Int(watts.rounded())) W", systemImage: "bolt.fill")
                        .monospacedDigit()
                        .help("Power the whole Mac is using")
                        .accessibilityLabel("Power use, \(Int(watts.rounded())) watts")
                }
                Spacer()
                Button("Open Waft") { open { openWindow(id: "main") } }
                Button("Settings", systemImage: "gearshape") { open { openSettings() } }.labelStyle(.iconOnly).help("Settings")
                Button("Quit", systemImage: "power") { NSApp.terminate(nil) }.labelStyle(.iconOnly).help("Quit Waft")
            }
        }
        .padding(16)
        .frame(width: 320)
        // Enough backing that whatever is behind the menu never competes with the numbers.
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.72))
        .animation(.smooth(duration: 0.25), value: model.mode)
        .onAppear { model.viewerAppeared() }
        .onDisappear { model.viewerDisappeared() }
        // The permission sheet belongs to the main window.
        .onChange(of: model.isShowingHelperPrompt) { _, isShowing in
            if isShowing { open { openWindow(id: "main") } }
        }
    }

    private func open(_ action: () -> Void) {
        dismiss()
        action()
        NSApp.activate()
    }
}

/// A name, a bar and a number, lined up in columns.
struct MeterRow: View {
    let name: String
    let value: String
    let amount: Double
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Text(name).frame(width: 72, alignment: .leading)
            Capsule()
                .fill(.quaternary)
                .overlay(alignment: .leading) {
                    GeometryReader { geometry in
                        let share = min(max(amount, 0), 1)
                        Capsule().fill(color).frame(width: share > 0 ? max(geometry.size.width * share, 5) : 0)
                    }
                }
                .frame(height: 5)
            Text(value).monospacedDigit().frame(width: 74, alignment: .trailing)
        }
        .animation(.smooth(duration: 0.4), value: amount)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}
