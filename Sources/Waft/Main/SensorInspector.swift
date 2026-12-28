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
        List {
            Section("Last Hour") { HistoryChart().listRowSeparator(.hidden) }
            ForEach(SensorGroup.allCases) { group in
                if let sensors = visible[group], !sensors.isEmpty {
                    Section {
                        ForEach(sensors) { SensorRow(sensor: $0) }
                    } header: {
                        header(group).componentDetail(group, id: group.id.rawValue, hover: hover, edge: .leading)
                    }
                }
            }
            // Not before the readings it adds to.
            if !visible.isEmpty {
                Toggle("Show unidentified sensors", isOn: $preferences.showsAllSensors)
                    .toggleStyle(.checkbox)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.sidebar)
        .onDisappear { hover.close() }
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
