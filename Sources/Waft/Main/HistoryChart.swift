import Accessibility
import SwiftUI
import UniformTypeIdentifiers
import WaftCore

extension History {
    /// How far back it goes. Right after Waft opens, that isn't an hour yet.
    var title: String {
        guard let first = samples.first, let last = samples.last else { return "Last minute" }
        let minutes = Int((last.date.timeIntervalSince(first.date) / 60).rounded())
        return minutes >= 60 ? "Last hour" : minutes > 1 ? "Last \(minutes) minutes" : "Last minute"
    }
}

/// The title in a view of its own, so that only it follows every reading.
struct HistoryTitle: View {
    @Environment(AppModel.self) private var model
    var body: some View { Text(model.history.title.capitalized) }
}

/// CPU and GPU temperature over the last hour. Drawn by hand, because Swift Charts lays the whole
/// chart out again for every reading.
struct HistoryChart: View {
    /// Smaller, and without the current values, for places that already show them.
    var isCompact = false
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var pointer: CGFloat?
    @State private var width: CGFloat = 0

    /// Room for the numbers on the right.
    private static let margin: CGFloat = 30

    var body: some View {
        let samples = model.history.thinned
        let nearest = pointer.flatMap { sample(at: $0, in: samples) }
        VStack(alignment: .leading, spacing: 6) {
            Text(isCompact && nearest == nil ? model.history.title : caption(nearest)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            Canvas { context, size in draw(samples, nearest, in: &context, size) }
                .frame(height: isCompact ? 60 : 106)
                .contentShape(.rect)
                .onContinuousHover { phase in
                    if case .active(let place) = phase { pointer = place.x } else { pointer = nil }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .accessibilityElement()
                .accessibilityLabel("CPU and GPU temperature, \(model.history.title.lowercased())")
                .accessibilityValue(caption(nil))
                .accessibilityChartDescriptor(description(samples))
            HStack(spacing: 12) {
                ForEach(Line.allCases, id: \.self) { line in
                    HStack(spacing: 4) {
                        Circle().fill(line.color(scheme)).frame(width: 7, height: 7)
                        Text(line.rawValue).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityHidden(true)
        }
        .padding(.vertical, isCompact ? 0 : 4)
        .contextMenu { Button("Export History…") { HistoryExport.run(model.history) } }
    }

    enum Line: String, CaseIterable {
        case cpu = "CPU", gpu = "GPU"

        func value(_ sample: Sample) -> Double? { self == .cpu ? sample.cpu : sample.gpu }

        /// Blue and orange already mean cold and hot elsewhere, so the lines use neither.
        func color(_ scheme: ColorScheme) -> Color {
            switch (self, scheme) {
            case (.cpu, .dark): Color(red: 0.596, green: 0.529, blue: 0.937)
            case (.gpu, .dark): Color(red: 0.039, green: 0.675, blue: 0.137)
            case (.cpu, _): Color(red: 0.416, green: 0.298, blue: 0.886)
            case (.gpu, _): Color(red: 0, green: 0.541, blue: 0.090)
            }
        }
    }

    // MARK: - Drawing

    private func draw(_ samples: [Sample], _ nearest: Sample?, in context: inout GraphicsContext, _ size: CGSize) {
        let values = samples.flatMap { [$0.cpu, $0.gpu] }.compactMap { $0 }.map(model.preferences.value)
        guard let first = samples.first, let last = samples.last, let scale = ChartScale(values) else { return }
        let duration = max(last.date.timeIntervalSince(first.date), 1), right = size.width - Self.margin
        // Lines and numbers need half their own height at the top and bottom.
        let top: CGFloat = 6, height = size.height - 2 * top
        func x(_ date: Date) -> CGFloat { right * date.timeIntervalSince(first.date) / duration }
        func y(_ value: Double) -> CGFloat { top + height * (1 - scale.share(of: value)) }

        for mark in scale.marks {
            let line = Path { $0.move(to: CGPoint(x: 0, y: y(mark))); $0.addLine(to: CGPoint(x: right, y: y(mark))) }
            context.stroke(line, with: .color(.primary.opacity(contrast == .increased ? 0.5 : 0.15)), lineWidth: 1)
            let number = Text(Int(mark).formatted()).font(.caption2).foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.55))
            context.draw(number, at: CGPoint(x: size.width, y: y(mark)), anchor: .trailing)
        }
        for line in Line.allCases {
            var path = Path()
            for sample in samples {
                guard let value = line.value(sample) else { continue }
                let point = CGPoint(x: x(sample.date), y: y(model.preferences.value(value)))
                if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(line.color(scheme)), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        guard let nearest else { return }
        let rule = Path { $0.move(to: CGPoint(x: x(nearest.date), y: 0)); $0.addLine(to: CGPoint(x: x(nearest.date), y: size.height)) }
        context.stroke(rule, with: .color(.primary.opacity(0.55)), lineWidth: 1)
        for line in Line.allCases {
            guard let value = line.value(nearest) else { continue }
            let dot = CGRect(x: x(nearest.date) - 3.5, y: y(model.preferences.value(value)) - 3.5, width: 7, height: 7)
            context.fill(Path(ellipseIn: dot), with: .color(line.color(scheme)))
        }
    }

    private func sample(at place: CGFloat, in samples: [Sample]) -> Sample? {
        guard let first = samples.first, let last = samples.last, width > Self.margin else { return nil }
        let share = min(max(place / (width - Self.margin), 0), 1)
        let date = first.date.addingTimeInterval(last.date.timeIntervalSince(first.date) * share)
        return samples.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    private func caption(_ sample: Sample?) -> String {
        guard let sample else {
            return "Now: CPU \(model.preferences.format(model.hottest(.cpu))), GPU \(model.preferences.format(model.hottest(.gpu)))"
        }
        return "\(sample.date.formatted(date: .omitted, time: .shortened)): CPU \(model.preferences.format(sample.cpu)), GPU \(model.preferences.format(sample.gpu))"
    }

    private func description(_ samples: [Sample]) -> Description {
        let start = samples.first?.date ?? .now
        return Description(start: start, lines: Line.allCases.map { line in
            (line.rawValue, samples.compactMap { sample in
                line.value(sample).map { (sample.date.timeIntervalSince(start) / 60, model.preferences.value($0)) }
            })
        })
    }

    /// Lets VoiceOver play the chart as sound and read its values.
    private struct Description: AXChartDescriptorRepresentable {
        let start: Date
        /// Minutes since then, and degrees.
        let lines: [(name: String, points: [(minutes: Double, value: Double)])]

        func makeChartDescriptor() -> AXChartDescriptor {
            let points = lines.flatMap(\.points), scale = ChartScale(points.map(\.value)), start = start
            return AXChartDescriptor(
                title: "Temperature over time", summary: nil,
                xAxis: AXNumericDataAxisDescriptor(title: "Time", range: 0...max(points.map(\.minutes).max() ?? 1, 1), gridlinePositions: []) {
                    start.addingTimeInterval($0 * 60).formatted(date: .omitted, time: .shortened)
                },
                yAxis: AXNumericDataAxisDescriptor(title: "Temperature", range: scale?.range ?? 0...100, gridlinePositions: scale?.marks ?? []) {
                    "\(Int($0.rounded())) degrees"
                },
                additionalAxes: [], series: lines.map { line in
                    AXDataSeriesDescriptor(name: line.name, isContinuous: true, dataPoints: line.points.map { AXDataPoint(x: $0.minutes, y: $0.value) })
                })
        }

        func updateChartDescriptor(_ descriptor: AXChartDescriptor) {
            let new = makeChartDescriptor()
            (descriptor.xAxis, descriptor.yAxis, descriptor.series) = (new.xAxis, new.yAxis, new.series)
        }
    }
}

@MainActor
enum HistoryExport {
    private static var open: NSSavePanel?

    static func run(_ history: History) {
        // From the menu bar, another app is in front.
        NSApp.activate()
        if let open { return open.makeKeyAndOrderFront(nil) }
        let panel = NSSavePanel()
        open = panel
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Waft History.csv"
        // Not modal, so Waft's other windows can still be used in the meantime.
        panel.begin { response in
            open = nil
            guard response == .OK, let url = panel.url else { return }
            do { try history.csv.write(to: url, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
        }
    }
}
