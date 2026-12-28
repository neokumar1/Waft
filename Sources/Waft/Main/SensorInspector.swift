import SwiftUI
import WaftCore
import WaftStage

extension SensorGroup {
    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "Memory"
        case .battery: "Battery"
        case .storage: "SSD"
        case .other: "Other"
        }
    }
}

struct SensorInspector: View {
    let stage: StageModel
    @Environment(AppModel.self) private var model
    @State private var hover = DetailHover()

    var body: some View {
        @Bindable var preferences = model.preferences
        let visible = Dictionary(grouping: model.visibleSensors, by: \.group)
        // A `List` takes three frames to build, just when the sidebar should start to move.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 11) {
                heading { Text("Last Hour") }
                HistoryChart()
                ForEach(SensorGroup.allCases) { group in
                    if let sensors = visible[group], !sensors.isEmpty {
                        heading { header(group).componentDetail(group, id: group.id.rawValue, hover: hover, edge: .leading) }
                        if group == .cpu, let note = model.coreNote {
                            Text(note).font(.caption).foregroundStyle(.secondary).padding(.top, -6)
                                .help("Apple decides where in the chip the sensors are, so there isn’t always one for each core.")
                        }
                        ForEach(sensors) { SensorRow(sensor: $0) }
                    }
                }
                // Not before the readings it adds to.
                if !visible.isEmpty {
                    Toggle("Show unidentified sensors", isOn: $preferences.showsAllSensors).toggleStyle(.checkbox).padding(.top, 8)
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 16)
        }
        // Rows end below the toolbar's buttons instead of running on behind them, and fade out just before.
        // Fading all of the sidebar would look the same, but macOS would do it again for every frame of the 3D Mac.
        .clipped()
        .overlay(alignment: .top) {
            SidebarBackground().frame(height: 10).mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)).allowsHitTesting(false)
        }
        .onDisappear { hover.close() }
    }

    private func heading(_ content: () -> some View) -> some View {
        content().font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 8).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func header(_ group: SensorGroup) -> some View {
        if let part = stage.stage?.partID(for: group) {
            Button { hover.close(); stage.focus(on: part) } label: {
                HStack {
                    Text(group.title)
                    Spacer()
                    Image(systemName: "scope").accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(stage.selection == part ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .help("Show the \(group.title) in the 3D model")
        } else {
            Button { hover.toggle(group.id.rawValue) } label: { Text(group.title) }.buttonStyle(.plain)
        }
    }
}

struct SidebarBackground: View {
    var body: some View { Color(nsColor: .windowBackgroundColor).overlay(.primary.opacity(0.04)) }
}

struct SensorRow: View {
    let sensor: Sensor
    @Environment(AppModel.self) private var model

    var body: some View {
        let value = model.temperatures[sensor.key]
        HStack(spacing: 8) {
            Circle().fill(value.map(Thermal.color) ?? .clear).frame(width: 8, height: 8)
            Text(sensor.name)
            Spacer()
            Text(model.preferences.format(value)).monospacedDigit()
        }
        .help("Highest since Waft opened: \(model.preferences.format(model.highs[sensor.key]))")
        .accessibilityElement()
        .accessibilityLabel(sensor.name)
        .accessibilityValue("\(model.preferences.spoken(value)), highest \(model.preferences.spoken(model.highs[sensor.key]))")
    }
}
