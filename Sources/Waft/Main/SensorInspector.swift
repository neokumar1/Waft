import Charts
import SwiftUI
import UniformTypeIdentifiers
import WaftCore
import WaftStage

extension SensorGroup {
    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "Memory"
        case .battery: "Battery"
        case .storage: "Storage"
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
            Toggle("Show unidentified sensors", isOn: $preferences.showsAllSensors)
                .toggleStyle(.checkbox)
                .listRowSeparator(.hidden)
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

struct HistoryChart: View {
    /// Smaller, and without the current values, for places that already show them.
    var isCompact = false
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @State private var selected: Date?

    private struct Line: Identifiable {
        var id: String
        var points: [(date: Date, value: Double)]
    }

    /// Blue and orange already mean cold and hot elsewhere, so the lines use neither.
    private var colors: KeyValuePairs<String, Color> {
        scheme == .dark
            ? ["CPU": Color(red: 0.596, green: 0.529, blue: 0.937), "GPU": Color(red: 0.039, green: 0.675, blue: 0.137)]
            : ["CPU": Color(red: 0.416, green: 0.298, blue: 0.886), "GPU": Color(red: 0, green: 0.541, blue: 0.090)]
    }

    var body: some View {
        let samples = thinned
        let nearest = selected.flatMap { date in samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) } }
        VStack(alignment: .leading, spacing: 6) {
            Text(isCompact && nearest == nil ? "Last hour" : caption(nearest)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Chart {
                ForEach(lines(samples)) { line in
                    ForEach(line.points, id: \.date) { point in
                        LineMark(x: .value("Time", point.date), y: .value("Temperature", point.value))
                    }
                    .foregroundStyle(by: .value("Part", line.id))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
                if let nearest {
                    RuleMark(x: .value("Time", nearest.date)).foregroundStyle(.secondary).lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartForegroundStyleScale(colors)
            .chartXSelection(value: $selected)
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 3)) { AxisGridLine(); AxisValueLabel() } }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: isCompact ? 84 : 130)
        }
        .padding(.vertical, isCompact ? 0 : 4)
        .contextMenu { Button("Export CSV…") { HistoryExport.run(model.history) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("CPU and GPU temperature over the last hour")
    }

    /// The chart is about 250 points wide, so an hour of samples needs thinning.
    private var thinned: [Sample] {
        let samples = model.history.samples
        let step = max(1, samples.count / 180)
        return samples.enumerated().filter { $0.offset.isMultiple(of: step) || $0.offset == samples.count - 1 }.map(\.element)
    }

    private func lines(_ samples: [Sample]) -> [Line] {
        [Line(id: "CPU", points: samples.compactMap { s in s.cpu.map { (s.date, model.preferences.value($0)) } }),
         Line(id: "GPU", points: samples.compactMap { s in s.gpu.map { (s.date, model.preferences.value($0)) } })]
    }

    private func caption(_ sample: Sample?) -> String {
        guard let sample else {
            return "Now: CPU \(model.preferences.format(model.hottest(.cpu))), GPU \(model.preferences.format(model.hottest(.gpu)))"
        }
        return "\(sample.date.formatted(date: .omitted, time: .shortened)): CPU \(model.preferences.format(sample.cpu)), GPU \(model.preferences.format(sample.gpu))"
    }
}

@MainActor
enum HistoryExport {
    static func run(_ history: History) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Waft History.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try history.csv.write(to: url, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
    }
}
