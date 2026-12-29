import SwiftUI
import WaftCore
import WaftStage

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var stage = StageModel()
    @State private var showsSidebarNow = DebugState.shows("inspector")
    /// Where things are in the window, so the Mac can stay clear of them.
    @State private var stageFrame = CGRect.zero
    @State private var headerFrame = CGRect.zero
    @State private var barHeight: CGFloat = 0
    /// Whether this window counts as one that somebody can see.
    @State private var isSeen = false
    @Environment(\.isStill) private var isStill

    private static let sidebar: CGFloat = 290

    var body: some View {
        @Bindable var model = model
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stageFrame = $0 }
            if let mac = model.mac {
                if stage.stage != nil || stage.poster != nil {
                    LiveStage(model: stage, name: mac.marketingName)
                        .opacity(stage.isLive || stage.poster != nil ? 1 : 0)
                    StageLabels(stage: stage, width: stageFrame.width - covered)
                }
                // The very first time, building the 3D Mac takes a second or two. On top, so that it's still seen while it fades.
                if stage.isEmpty {
                    PlainArtwork().padding(.trailing, covered).padding(.bottom, barHeight).zIndex(1).transition(.opacity.animation(.easeOut(duration: 0.15)))
                }
            }
        }
        // The Mac runs under the toolbar.
        .ignoresSafeArea()
        .overlay(alignment: .topLeading) {
            IdentityHeader(isNarrow: stageFrame.width - covered < 900)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { headerFrame = $0 }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                // Up close the Mac needs the room, and by then you know which one it is.
                .opacity(stage.hidesHeader ? 0 : 1)
                .animation(.smooth(duration: 0.25), value: stage.hidesHeader)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 12) {
                if model.isWelcoming {
                    if model.mac != nil { WelcomeCard(stage: stage).transition(.inTurn) }
                } else {
                    InvitationBar()
                    if model.hasFans, model.isReady { FanBar().transition(.inTurn) }
                }
            }
            .animation(.smooth(duration: 0.3), value: model.invitation)
            .motion(.smooth(duration: 0.35), value: model.isWelcoming)
            .animation(.easeOut(duration: 0.2), value: model.isReady)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 > 0 ? $0 + 24 : 0 }
            .padding(.bottom, 24)
            .padding(.trailing, covered)
        }
        // Not an `inspector`: that one pushes everything out of the window and then snaps it back.
        // Here the camera moves the Mac aside while the sidebar comes in.
        .overlay(alignment: .trailing) {
            if showsSidebar.wrappedValue {
                SensorInspector(stage: stage)
                    .frame(width: Self.sidebar)
                    .background {
                        SidebarBackground()
                            .overlay(alignment: .leading) { Rectangle().fill(.separator).frame(width: 1) }
                            .ignoresSafeArea()
                    }
                    .transition(isStill ? .opacity : .move(edge: .trailing))
            }
        }
        .motion(.stage, value: showsSidebar.wrappedValue)
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItemGroup {
                if stage.canLookInside {
                    Button(stage.insideTitle, systemImage: stage.isInside ? "square.3.layers.3d.down.right" : "square.3.layers.3d.top.filled") {
                        stage.toggleInside()
                    }
                    .help(stage.isInside ? "Close the case" : "Look inside this Mac")
                }
                Button("Temperatures", systemImage: "sidebar.trailing") { showsSidebar.wrappedValue.toggle() }
                    .help("Show or hide temperatures")
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .sheet(isPresented: $model.isShowingFanPrompt) { FanPrompt() }
        .environment(\.isCovered, stage.isCovered)
        // Building the 3D Mac keeps the main thread busy, so the first readings go before it, and
        // with a picture to look at the fan bar can finish appearing too.
        .task(id: model.isReady ? model.mac?.deviceModelCodes : nil) {
            guard model.isReady, let mac = model.mac else { return }
            guard let body = model.body else { return stage.clear() }
            if stage.poster != nil { try? await Task.sleep(for: .milliseconds(250)) }
            await stage.load(body: body, finish: model.artwork?.finish ?? MacArtwork.finish(of: mac), mac: mac, reading: model.stageReading)
            guard !Task.isCancelled else { return }
            if stage.hasFailed { model.events.note(.noStage) }
            if DebugState.shows("inside") { stage.toggleInside() }
            if DebugState.shows("covered") { await DebugState.cover() }
            if DebugState.shows("tour") { await DebugState.tour(model, stage) }
            if DebugState.shows("modes") { await DebugState.stepModes(model) }
            if DebugState.shows("switch") { await DebugState.switchModes(model) }
        }
        .onChange(of: room, initial: true) { stage.fit(room) }
        .onAppear {
            stage.prepare(with: model.takePoster())
            stage.isAsOpened = { model.mode == (model.preferences.smartWasOn ? .smart : .system) && model.invitation == nil && !model.isWelcoming }
            see(true)
            DebugState.reached("window")
            model.windowOpened()
            model.stage = stage
        }
        .onChange(of: stage.isCovered) { see(!stage.isCovered) }
        .onDisappear {
            see(false)
            model.stage = nil
            stage.unload()
            // Closing the window is one way to be done with the first steps, or with an update.
            model.finishWelcome()
        }
    }
}

extension MainView {
    private func see(_ isSeen: Bool) {
        guard isSeen != self.isSeen else { return }
        self.isSeen = isSeen
        if isSeen { model.viewerAppeared() } else { model.viewerDisappeared() }
    }

    /// Opens the way it was left.
    private var showsSidebar: Binding<Bool> {
        DebugState.isOn ? $showsSidebarNow : Bindable(model.preferences).showsTemperatures
    }

    private var covered: CGFloat { showsSidebar.wrappedValue ? Self.sidebar : 0 }

    private var room: StageRoom {
        StageRoom(size: stageFrame.size, header: headerFrame.offsetBy(dx: -stageFrame.minX, dy: -stageFrame.minY), coveredBottom: barHeight, coveredRight: covered)
    }
}

/// The 3D Mac in a view of its own, so that only it follows every reading.
private struct LiveStage: View {
    let model: StageModel
    let name: String
    @Environment(AppModel.self) private var app
    var body: some View { StageView(model: model, stage: model.stage, reading: app.stageReading, name: name) }
}

/// Which Mac this is.
struct IdentityHeader: View {
    /// Two short rows instead of a long one, which would run into the Mac.
    var isNarrow = false
    @Environment(AppModel.self) private var model

    var body: some View {
        if let mac = model.mac {
            HStack(alignment: .top, spacing: 14) {
                if let artwork = model.artwork {
                    Image(nsImage: artwork.image).resizable().scaledToFit().frame(width: 60, height: 60).accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(mac.computerName).font(.title2.weight(.semibold))
                    Text(mac.marketingName).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        let specs = specs(mac), perRow = isNarrow ? 2 : specs.count
                        ForEach(Array(stride(from: 0, to: specs.count, by: perRow)), id: \.self) { start in
                            HStack(spacing: 14) {
                                ForEach(specs[start..<min(start + perRow, specs.count)], id: \.self) { Text($0) }
                            }
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 3)
                }
            }
            // Clears the air behind the words. Invisible otherwise, because it matches the window.
            .background {
                Color(nsColor: .windowBackgroundColor).opacity(0.9).padding(.horizontal, -14).padding(.vertical, -8).blur(radius: 16)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .allowsHitTesting(false)
        }
    }

    private func specs(_ mac: MacIdentity) -> [String] {
        [mac.chip, "\(mac.cpuCores)-core CPU", mac.gpuCores.map { "\($0)-core GPU" }, "\(mac.memoryGB) GB",
         // The model shows any fans. Having none explains why there's nothing to control.
         mac.fanCount == 0 ? "Fanless" : nil].compactMap { $0 }
    }
}

/// macOS's own picture of this Mac. Shown until the 3D one is there, and for good where there can't be one.
struct PlainArtwork: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let image = model.artwork?.image {
            Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 420).accessibilityHidden(true)
        }
    }
}

/// Names and readings that follow the parts inside the Mac.
struct StageLabels: View {
    let stage: StageModel
    let width: CGFloat
    @Environment(AppModel.self) private var model
    /// Measured once per label, because the text width decides how far a label sits from its part.
    @State private var widths: [String: CGFloat] = [:]
    @State private var hover = DetailHover()

    var body: some View {
        let places = LabelLayout.offsets(for: stage.labels.map(\.point), widths: stage.labels.map { widths[$0.id] ?? 110 })
        ZStack(alignment: .topLeading) {
            ForEach(Array(zip(stage.labels, places)), id: \.0.id) { label, offset in
                Path { path in
                    path.move(to: label.point)
                    path.addLine(to: CGPoint(x: label.point.x + offset.width, y: label.point.y + offset.height))
                }
                .stroke(.secondary, lineWidth: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(entrance(of: label))
            }
            ForEach(Array(zip(stage.labels, places)), id: \.0.id) { label, offset in
                button(label, at: CGPoint(x: label.point.x + offset.width, y: label.point.y + offset.height))
                    .transition(entrance(of: label))
            }
        }
        .onChange(of: stage.labels.isEmpty) { hover.close() }
        .task { if DebugState.shows("hovers") { await DebugState.hover(hover, over: stage) } }
        .onDisappear { hover.close() }
    }

    /// From left to right.
    private func entrance(of label: StageLabel) -> AnyTransition {
        .following(stage.labels.filter { $0.point.x < label.point.x }.count)
    }

    private func button(_ label: StageLabel, at place: CGPoint) -> some View {
        let edge: Edge = place.x < width * 0.45 ? .leading : .trailing
        return Button { hover.close(); stage.focus(on: label.id) } label: { pill(label) }
            .buttonStyle(.plain)
            .componentDetail(label.group, id: label.id, hover: hover, edge: edge)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { widths[label.id] = $0 }
            .position(place)
            .accessibilityLabel("\(name(label)), \(spoken(label))")
    }

    private func pill(_ label: StageLabel) -> some View {
        HStack(spacing: 5) {
            Text(name(label))
            let shown = value(label)
            Group {
                // Rolling is drawn by the processor, and seven temperatures at once cost it as much as half the 3D Mac.
                if label.fan == nil { Text(shown.text) } else { Text(shown.text).rolling(shown.number, text: shown.text) }
            }
            .fontWeight(.semibold).monospacedDigit()
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        // Nearly solid, because a dark Mac would turn glass grey and hide the words.
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.9), in: .capsule)
        .overlay {
            let isSelected = stage.selection == label.id
            Capsule().strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.18)), lineWidth: isSelected ? 1.5 : 1)
        }
        .fixedSize()
    }

    private func name(_ label: StageLabel) -> String {
        label.fan.map { FanNames.name($0, of: model.fans.count) } ?? label.name
    }

    private func value(_ label: StageLabel) -> (text: String, number: Double) {
        if let fan = label.fan { return model.shownFans.first { $0.id == fan }.map { (FanNames.speed($0.rpm), $0.rpm) } ?? ("–", 0) }
        let temperature = label.group.flatMap(model.hottest)
        return (model.preferences.format(temperature), temperature ?? 0)
    }

    private func spoken(_ label: StageLabel) -> String {
        label.fan != nil ? value(label).text : model.preferences.spoken(label.group.flatMap(model.hottest))
    }
}

/// Puts each label beside its part, pointing away from its neighbours. The result
/// changes smoothly with the camera, so labels glide instead of jumping.
enum LabelLayout {
    /// A label's height and the least space between two of them.
    static let height = 26.0, gap = 5.0

    static func offsets(for points: [CGPoint], widths: [CGFloat]) -> [CGSize] {
        var offsets = points.indices.map { index in
            // On its own, a label sits above its part.
            var x = 0.0, y = -0.3
            for other in points.indices where other != index {
                let dx = points[index].x - points[other].x, dy = points[index].y - points[other].y
                let distance = max(hypot(dx, dy), 1)
                let weight = max(0, 1 - distance / 150)
                x += dx / distance * weight
                y += dy / distance * weight
            }
            let length = max(hypot(x, y), 0.001)
            return CGSize(width: x / length * (widths[index] / 2 + 22), height: y / length * 34)
        }
        // Then nudges apart any that still touch, up and down only. A few rounds settle it.
        for _ in 0..<12 {
            for a in points.indices {
                for b in points.indices where b > a {
                    let acrossGap = abs(points[a].x + offsets[a].width - points[b].x - offsets[b].width) - (widths[a] + widths[b]) / 2
                    guard acrossGap < gap else { continue }
                    let down = points[b].y + offsets[b].height - points[a].y - offsets[a].height
                    let missing = height + gap - abs(down)
                    guard missing > 0 else { continue }
                    // Labels only just side by side are nudged only a little, so nothing jumps.
                    let nudge = missing / 2 * min(1, (gap - acrossGap) / 20) * (down >= 0 ? 1 : -1)
                    offsets[a].height -= nudge
                    offsets[b].height += nudge
                }
            }
        }
        return offsets
    }
}
