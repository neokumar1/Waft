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
        Group {
            if model.menuBar.isEmpty { Image(systemName: "fan") } else { Image(nsImage: model.menuBar.image) }
        }
        .accessibilityLabel(spoken)
        // The sheet that asks for permission belongs to the main window, which may be closed.
        .onChange(of: model.isShowingFanPrompt) { _, isShowing in
            guard isShowing else { return }
            openWindow(id: "main")
            if !DebugState.isOn { NSApp.activate() }
        }
        // The Dock icon comes and goes with the choice in Settings, unless the main window is keeping it.
        .onChange(of: model.preferences.staysInMenuBar) { _, stays in
            guard !DebugState.isOn, !NSApp.windows.contains(where: { $0.identifier?.rawValue == "main" && ($0.isVisible || $0.isMiniaturized) }) else { return }
            NSApp.setActivationPolicy(stays ? .accessory : .regular)
            NSApp.activate()
        }
        .task {
            // The menu bar item is always there, so it's what starts the app.
            delegate.model = model
            delegate.openMain = { openWindow(id: "main") }
            (Appearance.allCases.first { DebugState.shows($0.rawValue) } ?? model.preferences.appearance).apply()
            let opensWindow = DebugState.isOn ? !DebugState.shows("menubar") : delegate.opensWindow(model.preferences)
            model.start(opensWindow: opensWindow)
            if opensWindow { openWindow(id: "main") }
            if DebugState.shows("menu") { openWindow(id: "menu") }
            if DebugState.shows("cards") { openWindow(id: "cards") }
            if DebugState.shows("settings") { openSettings() }
            if DebugState.shows("report") { openWindow(id: ReportView.window) }
            if DebugState.shows("reopens") {
                for _ in 0..<40 {
                    try? await Task.sleep(for: .seconds(3))
                    dismissWindow(id: "main")
                    try? await Task.sleep(for: .seconds(1.5))
                    openWindow(id: "main")
                }
            }
            if DebugState.shows("closes") {
                try? await Task.sleep(for: .seconds(6))
                dismissWindow(id: "main")
            }
        }
    }
}

extension MenuBarLabel {
    private var spoken: String {
        let fans = model.menuBar.fans.isEmpty ? [] : model.shownFans.map { "\(FanNames.name($0.id, of: model.shownFans.count)) \(FanNames.speed($0.rpm))" }
        let temperature = model.menuBar.temperature == nil ? [] : [model.preferences.spoken(model.hottestCore)]
        return (["Waft"] + temperature + fans).joined(separator: ", ")
    }
}

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.dismiss) private var dismiss
    @State private var hover = DetailHover()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.hasFans {
                VStack(spacing: 8) {
                    FanModePicker()
                    FanStatusText().font(.callout)
                }
                .frame(maxWidth: .infinity)
                // The menu itself changes size at once, so only the sliders fade.
                if model.mode == .manual { ManualSliders().transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2)), removal: .identity)) }
                VStack(spacing: 7) {
                    ForEach(model.shownFans) { fan in
                        MeterRow(name: FanNames.name(fan.id, of: model.shownFans.count), value: FanNames.speed(fan.rpm),
                                 amount: fan.maximum > 0 ? fan.rpm / fan.maximum : 0, color: .accentColor)
                    }
                }
                Divider()
            }
            VStack(spacing: 7) {
                ForEach(SensorGroup.detailed) { group in
                    if let value = model.hottest(group) {
                        // From a cool room to the point where macOS slows the chip.
                        Button { hover.toggle(group.id.rawValue) } label: {
                            MeterRow(name: group.title, value: model.preferences.format(value),
                                     amount: (value - 20) / 85, color: Thermal.color(value))
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .componentDetail(group, id: group.id.rawValue, hover: hover, edge: .leading)
                    }
                }
            }
            Divider()
            HistoryChart(isCompact: true)
            Divider()
            if let newer = model.updates.newer {
                HStack {
                    Text("Waft \(newer.description) is available")
                    Spacer()
                    Link("Download…", destination: Project.downloads)
                }
                .font(.callout)
                Divider()
            }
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
        .onAppear { model.viewerAppeared() }
        .onDisappear { model.viewerDisappeared(); hover.close() }
        .onChange(of: model.isShowingFanPrompt) { _, isShowing in if isShowing { dismiss() } }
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
        .motion(.smooth(duration: 0.4), value: amount)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}
