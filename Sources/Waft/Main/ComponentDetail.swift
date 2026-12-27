import SwiftUI
import WaftCore
import WaftStage

extension SensorGroup {
    /// Parts with more to tell than a temperature.
    static let detailed: [SensorGroup] = [.cpu, .gpu, .memory, .storage, .battery]
}

/// A card with more about one part. It reads its numbers only while it's open.
struct ComponentCard: View {
    let group: SensorGroup
    @Environment(AppModel.self) private var model
    @State private var stats: ComponentStats?
    @State private var health: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(group == .storage ? "SSD" : group.title).font(.headline)
                Spacer()
                Text(headline).font(.headline).monospacedDigit()
            }
            content
            Divider()
            temperatures
        }
        .font(.callout)
        .padding(14)
        .frame(width: 264)
        .task {
            let reader = ComponentReader()
            if group == .battery { Task { health = await ComponentReader.batteryHealth() } }
            stats = await reader.read(group)
            // Load and speed need two readings, so take the second one quickly.
            var wait = Duration.milliseconds(400)
            while (try? await Task.sleep(for: wait)) != nil {
                if let next = await reader.read(group) { stats = next }
                wait = .seconds(1)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(group.title) details")
    }

    private var headline: String {
        switch stats {
        case .cpu(let cpu): percent(cpu.load)
        case .gpu(let gpu): gpu.load.map(percent) ?? ""
        case .memory(let memory): percent(Double(memory.used) / Double(max(memory.total, 1)))
        case .storage(let storage): "\(space(storage.free)) free"
        case .battery(let battery): battery.charge.map(percent) ?? ""
        case nil: ""
        }
    }

    @ViewBuilder
    private var content: some View {
        switch stats {
        case .cpu(let cpu):
            CoreBars(cores: cpu.cores)
            // Always three lines, so the card doesn't change height as apps come and go.
            VStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    let app = index < cpu.apps.count ? cpu.apps[index] : nil
                    row(app?.name ?? " ", app.map { $0.load.formatted(.percent.precision(.fractionLength(1))) } ?? " ")
                        .accessibilityHidden(app == nil)
                }
            }
        case .gpu(let gpu):
            if let load = gpu.load { DetailBar(amount: load) }
            rows([("Cores", model.mac?.gpuCores.map(String.init)), ("Memory in use", gpu.memory.map { size($0) })])
        case .memory(let memory):
            DetailBar(amount: Double(memory.used) / Double(max(memory.total, 1)))
            rows([
                ("Used", "\(size(memory.used)) of \(size(memory.total))"),
                ("Compressed", size(memory.compressed)),
                ("Cached files", size(memory.cached)),
                ("Swap used", memory.swap.map { size($0) }),
                ("Pressure", memory.pressure.map(name)),
            ])
        case .storage(let storage):
            DetailBar(amount: 1 - Double(storage.free) / Double(max(storage.total, 1)))
            rows([
                ("Used", "\(space(storage.total - storage.free)) of \(space(storage.total))"),
                ("Reading", storage.reading.map(rate) ?? "–"),
                ("Writing", storage.writing.map(rate) ?? "–"),
            ])
        case .battery(let battery):
            if let charge = battery.charge { DetailBar(amount: charge) }
            rows([
                (battery.isCharging ? "Full in" : "Time left", time(battery)),
                (battery.watts ?? 0 > 0 ? "Charging at" : "Using", battery.watts.map { "\(abs($0).formatted(.number.precision(.fractionLength(1)))) W" }),
                ("Maximum capacity", health ?? "–"),
                ("Cycles", battery.cycles.map(String.init)),
            ])
        case nil:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
        }
    }

    private var temperatures: some View {
        let sensors = model.sensors.filter { $0.group == group }
        let now = sensors.compactMap { model.temperatures[$0.key] }
        let high = sensors.compactMap { model.highs[$0.key] }.max()
        return rows(now.count > 1
            ? [("Average", model.preferences.format(now.reduce(0, +) / Double(now.count))),
               ("Hottest", model.preferences.format(now.max())),
               ("Highest since opening", model.preferences.format(high))]
            : [("Temperature", model.preferences.format(now.first)), ("Highest since opening", model.preferences.format(high))])
    }

    /// Leaves out whatever this Mac doesn't report.
    private func rows(_ items: [(String, String?)]) -> some View {
        VStack(spacing: 5) {
            ForEach(items.compactMap { name, value in value.map { (name, $0) } }, id: \.0) { row($0.0, $0.1) }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 12)
            Text(value).monospacedDigit().layoutPriority(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
    /// Memory counts in powers of 1,024, as the "32 GB" on the box does.
    private func size(_ bytes: Int64) -> String { "\((Double(bytes) / 1_073_741_824).formatted(.number.precision(.fractionLength(0...1)))) GB" }
    /// Disks count in powers of 1,000.
    private func space(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000_000
            ? "\((Double(bytes) / 1e12).formatted(.number.precision(.fractionLength(0...2)))) TB"
            : "\((Double(bytes) / 1e9).formatted(.number.precision(.fractionLength(0)))) GB"
    }
    private func rate(_ value: Double) -> String { "\(Int64(value).formatted(.byteCount(style: .file, spellsOutZero: false)))/s" }

    private func time(_ battery: BatteryStats) -> String {
        guard let minutes = battery.minutes else { return battery.isPluggedIn && !battery.isCharging ? "Plugged in" : "–" }
        return Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    private func name(_ pressure: MemoryStats.Pressure) -> String {
        switch pressure {
        case .normal: "Normal"
        case .elevated: "Elevated"
        case .critical: "Critical"
        }
    }
}

private struct DetailBar: View {
    let amount: Double

    var body: some View {
        Capsule().fill(.quaternary)
            .overlay(alignment: .leading) {
                GeometryReader { Capsule().fill(.tint).frame(width: $0.size.width * min(max(amount, 0), 1)) }
            }
            .clipShape(.capsule)
            .frame(height: 6)
            .animation(.smooth(duration: 0.4), value: amount)
            .accessibilityHidden(true)
    }
}

/// One bar per core, with the same kinds of core side by side.
private struct CoreBars: View {
    let cores: [CPUStats.Core]

    private var kinds: [(name: String, cores: [CPUStats.Core])] {
        var result: [(name: String, cores: [CPUStats.Core])] = []
        for core in cores {
            let name = core.kind ?? "Cores"
            if let index = result.firstIndex(where: { $0.name == name }) { result[index].cores.append(core) } else { result.append((name, [core])) }
        }
        return result
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(kinds, id: \.name) { kind in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 2) {
                        ForEach(Array(kind.cores.enumerated()), id: \.offset) { _, core in
                            RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                                .overlay(alignment: .bottom) {
                                    GeometryReader { space in
                                        Rectangle().fill(.tint)
                                            .frame(height: space.size.height * core.load)
                                            .frame(maxHeight: .infinity, alignment: .bottom)
                                    }
                                }
                                .clipShape(.rect(cornerRadius: 3))
                        }
                    }
                    .frame(height: 38)
                    Text(kind.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                .frame(maxWidth: .infinity)
                .layoutPriority(Double(kind.cores.count))
                .accessibilityElement()
                .accessibilityLabel("\(kind.name), \(kind.cores.count) cores")
                .accessibilityValue((kind.cores.map(\.load).reduce(0, +) / Double(kind.cores.count)).formatted(.percent.precision(.fractionLength(0))))
            }
        }
        .animation(.smooth(duration: 0.4), value: cores)
    }
}

/// Shows a part's card after the pointer rests on it. Only one card is open at a time,
/// and moving onto the card keeps it open.
@MainActor @Observable
final class DetailHover {
    private(set) var shown: String?
    @ObservationIgnored private var pending: Task<Void, Never>?

    func point(at id: String, inside: Bool) {
        pending?.cancel()
        // Once a card is open, its neighbours open faster.
        let wait: Duration = inside ? (shown == nil ? .milliseconds(450) : .milliseconds(120)) : .milliseconds(250)
        pending = Task {
            guard (try? await Task.sleep(for: wait)) != nil else { return }
            if inside {
                // Not in the middle of turning the Mac.
                if NSEvent.pressedMouseButtons == 0 { shown = id }
            } else if shown == id { shown = nil }
        }
    }

    func keepOpen() { pending?.cancel() }
    func toggle(_ id: String) { pending?.cancel(); shown = shown == id ? nil : id }
    func close() { pending?.cancel(); shown = nil }
    func closed(_ id: String) { if shown == id { shown = nil } }
}

extension View {
    /// - Parameter id: Tells apart several places that show the same part.
    @ViewBuilder
    func componentDetail(_ group: SensorGroup?, id: String, hover: DetailHover, edge: Edge) -> some View {
        if let group, SensorGroup.detailed.contains(group) {
            onHover { hover.point(at: id, inside: $0) }
                .popover(isPresented: Binding(get: { hover.shown == id }, set: { if !$0 { hover.closed(id) } }), arrowEdge: edge) {
                    ComponentCard(group: group)
                        .onHover { if $0 { hover.keepOpen() } else { hover.point(at: id, inside: false) } }
                }
        } else {
            self
        }
    }
}
