import SwiftUI
import WaftCore
import WaftStage

extension SensorGroup {
    /// Parts with more to tell than a temperature.
    static let detailed: [SensorGroup] = [.cpu, .gpu, .memory, .storage, .battery]
}

/// A card with more about one part.
struct ComponentCard: View {
    let group: SensorGroup
    @Environment(AppModel.self) private var model

    private var stats: ComponentStats? { model.details.stats[group] }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(group.title).font(.headline).accessibilityAddTraits(.isHeader)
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
                ("Maximum capacity", model.details.batteryHealth ?? "–"),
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
            .motion(.smooth(duration: 0.4), value: amount)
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
                        ForEach(kind.cores.indices, id: \.self) { bar(kind.cores[$0].load) }
                    }
                    .frame(height: 38)
                    Text(kind.name).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                }
                .frame(maxWidth: .infinity)
                .layoutPriority(Double(kind.cores.count))
                .accessibilityElement()
                .accessibilityLabel("\(kind.name), \(kind.cores.count) \(kind.cores.count == 1 ? "core" : "cores")")
                .accessibilityValue(average(kind.cores).formatted(.percent.precision(.fractionLength(0))))
            }
        }
        .motion(.smooth(duration: 0.4), value: cores)
    }

    private func average(_ cores: [CPUStats.Core]) -> Double {
        let total: Double = cores.reduce(0) { $0 + $1.load }
        return total / Double(max(cores.count, 1))
    }

    private func bar(_ load: Double) -> some View {
        RoundedRectangle(cornerRadius: 3).fill(.quaternary)
            .overlay(alignment: .bottom) {
                GeometryReader { space in
                    Rectangle().fill(.tint)
                        .frame(height: space.size.height * load)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .clipShape(.rect(cornerRadius: 3))
    }
}

/// Shows a part's card while the pointer rests on its name. There's one card for all the
/// names in a window: it glides from one to the next, and what's on it fades over.
/// The pointer passes through the card, so it never hides a name from it.
@MainActor @Observable
final class DetailHover {
    /// The place the card belongs to, while it's open.
    private(set) var shown: String?

    @ObservationIgnored private var places: [String: Place] = [:]
    @ObservationIgnored private var popover: NSPopover?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private weak var details: ComponentDetails?

    fileprivate struct Place {
        weak var view: NSView?
        var group: SensorGroup
        var edge: Edge
        var model: AppModel
    }

    fileprivate func set(_ place: Place, for id: String) { places[id] = place }

    func point(at id: String, inside: Bool) {
        pending?.cancel()
        // Long enough to tell resting from passing by, and shorter once a card is open.
        // After leaving, it waits for the pointer to cross the gap to the next name.
        let wait: Duration = inside ? (shown == nil ? .milliseconds(120) : .milliseconds(40)) : .milliseconds(150)
        pending = Task {
            guard (try? await Task.sleep(for: wait, tolerance: .milliseconds(5))) != nil else { return }
            if inside {
                // Not in the middle of turning the Mac.
                if NSEvent.pressedMouseButtons == 0 { open(id) }
            } else if shown == id {
                close()
            }
        }
    }

    func toggle(_ id: String) { if shown == id { close() } else { pending?.cancel(); open(id) } }

    func close() {
        pending?.cancel()
        monitor.map(NSEvent.removeMonitor)
        monitor = nil
        details?.open = nil
        shown = nil
        popover?.animates = true
        popover?.close()
    }

    private static let fade = 0.18
    private var isStill: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || DebugState.shows("still") }

    private func open(_ id: String) {
        guard id != shown, let place = places[id], let view = place.view, view.window != nil else { return }
        details = place.model.details
        details?.open = place.group
        shown = id
        let popover = popover ?? NSPopover()
        self.popover = popover
        // Where the card is now, if there is one.
        let last = popover.isShown ? popover.contentViewController?.view.window?.frame : nil
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.hasFullSizeContent = true
        let card = DetailCard(group: place.group, model: place.model)
        let host = popover.contentViewController as? NSHostingController<DetailCard> ?? NSHostingController(rootView: card)
        host.sizingOptions = .preferredContentSize
        if last != nil {
            let change = CATransition()
            change.type = .fade
            change.duration = Self.fade
            host.view.layer?.add(change, forKey: kCATransition)
        }
        host.rootView = card
        popover.contentViewController = host
        popover.contentSize = host.sizeThatFits(in: CGSize(width: 264, height: 1000))
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: place.edge.beside)
        host.view.window?.ignoresMouseEvents = true
        if let panel = host.view.window { if let last { glide(panel, from: last, for: id) } else { fadeIn(panel) } }
        watchForInput()
    }

    private func fadeIn(_ panel: NSWindow) {
        panel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { $0.duration = Self.fade; panel.animator().alphaValue = 1 }
    }

    /// A popover changes places in one jump. This takes it back to where it was and lets it travel.
    private func glide(_ panel: NSWindow, from last: NSRect, for id: String) {
        guard !isStill, let popover, let place = places[id], let view = place.view else { return }
        let goal = panel.frame, size = popover.contentSize
        panel.setFrame(last, display: false)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            panel.animator().setFrame(goal, display: true)
        } completionHandler: { [weak self] in
            // Its first numbers can arrive on the way and change its height.
            MainActor.assumeIsolated {
                guard self?.shown == id, popover.contentSize != size else { return }
                popover.show(relativeTo: view.bounds, of: view, preferredEdge: place.edge.beside)
            }
        }
    }

    /// Clicking, scrolling or Escape closes the card.
    private func watchForInput() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .magnify, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                guard event.specialKey == nil, event.charactersIgnoringModifiers == "\u{1B}" else { return event }
                close()
                return nil
            }
            // A click on a name belongs to that name's own button.
            if event.type != .leftMouseDown || !isOnPlace(event) { close() }
            return event
        }
    }

    private func isOnPlace(_ event: NSEvent) -> Bool {
        places.values.contains { place in
            guard let view = place.view, let window = event.window, view.window === window else { return false }
            return view.convert(view.bounds, to: nil).contains(event.locationInWindow)
        }
    }
}

private struct DetailCard: View {
    let group: SensorGroup
    let model: AppModel

    var body: some View {
        // Its own identity per part, so bars don't slide from one part's numbers to the next.
        ComponentCard(group: group).id(group).environment(model)
            // Glass alone would let the 3D Mac show through and compete with the numbers.
            .background { Color(nsColor: .windowBackgroundColor).opacity(0.88).ignoresSafeArea() }
    }
}

/// Marks where a name is, for the card's arrow to point at.
private struct DetailPlace: NSViewRepresentable {
    let id: String
    let group: SensorGroup
    let edge: Edge
    let hover: DetailHover
    let model: AppModel

    final class Marker: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) { hover.set(.init(view: view, group: group, edge: edge, model: model), for: id) }
}

private extension Edge {
    /// The side of a view, in AppKit's terms, for a card placed on this side of it.
    @MainActor var beside: NSRectEdge {
        switch self {
        case .top: .maxY
        case .bottom: .minY
        case .leading: NSApp.userInterfaceLayoutDirection == .rightToLeft ? .maxX : .minX
        case .trailing: NSApp.userInterfaceLayoutDirection == .rightToLeft ? .minX : .maxX
        }
    }
}

private struct ComponentDetailModifier: ViewModifier {
    let group: SensorGroup
    let id: String
    let hover: DetailHover
    let edge: Edge
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .onHover { hover.point(at: id, inside: $0) }
            .background { DetailPlace(id: id, group: group, edge: edge, hover: hover, model: model) }
            .accessibilityAction(named: "Show Details") { hover.toggle(id) }
    }
}

extension View {
    /// - Parameter id: Tells apart several places that show the same part.
    @ViewBuilder
    func componentDetail(_ group: SensorGroup?, id: String, hover: DetailHover, edge: Edge) -> some View {
        if let group, SensorGroup.detailed.contains(group) {
            modifier(ComponentDetailModifier(group: group, id: id, hover: hover, edge: edge))
        } else {
            self
        }
    }
}
