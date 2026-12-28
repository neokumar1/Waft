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
