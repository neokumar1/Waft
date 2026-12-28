import SwiftUI
import WaftCore
import WaftStage

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var stage = StageModel()
    @State private var showsInspectorNow = DebugState.shows("inspector")
    /// Where things are in the window, so the Mac can stay clear of them.
    @State private var stageFrame = CGRect.zero
    @State private var headerFrame = CGRect.zero
    @State private var barHeight: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        ZStack {
            Color(nsColor: .windowBackgroundColor)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stageFrame = $0 }
            if let mac = model.mac {
                if let current = stage.stage {
                    StageView(model: stage, stage: current, reading: model.stageReading, name: mac.marketingName)
                        .opacity(stage.isLive || stage.poster != nil ? 1 : 0)
                    StageLabels(stage: stage, width: stageFrame.width)
                } else if model.body == nil || stage.hasFailed {
                    PlainArtwork()
                }
                if let poster = stage.poster { PosterView(poster: poster, stage: stage).opacity(stage.isLive ? 0 : 1) }
            }
        }
        // The Mac runs under the toolbar but stops at the inspector, so nothing hides behind it.
        .ignoresSafeArea(edges: [.top, .bottom, .leading])
        .overlay(alignment: .topLeading) {
            IdentityHeader(isNarrow: stageFrame.width < 900)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { headerFrame = $0 }
                .padding(.horizontal, 24)
                .padding(.top, 8)
                // Up close the Mac needs the room, and by then you know which one it is.
                .opacity(stage.hidesHeader ? 0 : 1)
                .animation(.smooth(duration: 0.25), value: stage.hidesHeader)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 12) {
                InvitationBar()
                if model.hasFans, model.isReady { FanBar().transition(.opacity) }
            }
            .animation(.smooth(duration: 0.3), value: model.invitation)
            .animation(.easeOut(duration: 0.2), value: model.isReady)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 > 0 ? $0 + 24 : 0 }
            .padding(.bottom, 24)
        }
        .inspector(isPresented: showsInspector) {
            SensorInspector(stage: stage).inspectorColumnWidth(min: 260, ideal: 290, max: 360)
        }
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItemGroup {
                if stage.stage != nil || stage.poster != nil {
                    Button(stage.isInside ? "Close Case" : "Look Inside", systemImage: stage.isInside ? "square.3.layers.3d.down.right" : "square.3.layers.3d.top.filled") {
                        stage.toggleInside()
                    }
                    .help(stage.isInside ? "Close the case" : "Look inside this Mac")
                    .keyboardShortcut("i")
                }
                Button("Temperatures", systemImage: "sidebar.trailing") { showsInspector.wrappedValue.toggle() }
                    .help("Show or hide temperatures")
            }
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .sheet(isPresented: $model.isShowingFanPrompt) { FanPrompt() }
        // Building the 3D Mac keeps the main thread busy, so the first readings go before it, and
        // with a picture to look at the fan bar can finish appearing too.
        .task(id: model.isReady ? model.mac?.deviceModelCodes : nil) {
            guard model.isReady, let body = model.body, let mac = model.mac else { return }
            if stage.poster != nil { try? await Task.sleep(for: .milliseconds(250)) }
            await stage.load(body: body, finish: model.artwork?.finish ?? .matching(artwork: nil), mac: mac)
            guard !Task.isCancelled else { return }
            if stage.hasFailed { model.events.note(.noStage) }
            if DebugState.shows("inside") { stage.toggleInside() }
            if DebugState.shows("tour") { await DebugState.tour(model, stage) }
            if DebugState.shows("switch") { await DebugState.switchModes(model) }
        }
        .onChange(of: room, initial: true) { stage.fit(room) }
        .onAppear {
            Opening.mark("window")
            stage.prepare(with: model.takePoster())
            stage.isAsOpened = { model.mode == (model.preferences.smartWasOn ? .smart : .system) && model.invitation == nil }
            model.viewerAppeared()
        }
        .onDisappear {
            model.viewerDisappeared()
            stage.unload()
        }
    }
}

extension MainView {
    /// Opens the way it was left.
    private var showsInspector: Binding<Bool> {
        DebugState.isOn ? $showsInspectorNow : Bindable(model.preferences).showsTemperatures
    }

    private var room: StageRoom {
        StageRoom(size: stageFrame.size, header: headerFrame.offsetBy(dx: -stageFrame.minX, dy: -stageFrame.minY), coveredBottom: barHeight)
    }
}

/// The Mac as it looked last time, in the place where the 3D one will be.
struct PosterView: View {
    let poster: Poster
    let stage: StageModel
    @State private var last = CGSize.zero

    var body: some View {
        GeometryReader { space in
            // The camera fits the height, so a window of another shape only shows more or less at the sides.
            let scale = poster.scene.scale * poster.scene.size.height / max(space.size.height, 1)
            Image(decorative: poster.image, scale: scale)
                .frame(width: space.size.width, height: space.size.height)
                .clipped()
        }
        .contentShape(.rect)
        // A drag that began on the picture goes on turning the 3D one.
        .gesture(DragGesture(minimumDistance: 1).onChanged { drag in
            stage.isTurningPoster = true
            stage.turn([Float(drag.translation.width - last.width), Float(drag.translation.height - last.height)])
            last = drag.translation
        }.onEnded { _ in
            stage.isTurningPoster = false
            last = .zero
        })
    }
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

/// Shown when Waft has no 3D model for this Mac yet.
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
            Path { path in
                for (label, offset) in zip(stage.labels, places) {
                    path.move(to: label.point)
                    path.addLine(to: CGPoint(x: label.point.x + offset.width, y: label.point.y + offset.height))
                }
            }
            .stroke(.secondary, lineWidth: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            ForEach(Array(zip(stage.labels, places)), id: \.0.id) { label, offset in
                button(label, at: CGPoint(x: label.point.x + offset.width, y: label.point.y + offset.height))
            }
        }
        .animation(.smooth(duration: 0.25), value: stage.labels.isEmpty)
        .onChange(of: stage.labels.isEmpty) { hover.close() }
        .onDisappear { hover.close() }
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
            Text(value(label)).fontWeight(.semibold).monospacedDigit()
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

    private func value(_ label: StageLabel) -> String {
        if let fan = label.fan { return model.fans.first { $0.id == fan }.map { FanNames.speed($0.rpm) } ?? "–" }
        return model.preferences.format(label.group.flatMap(model.hottest))
    }

    private func spoken(_ label: StageLabel) -> String {
        label.fan != nil ? value(label) : model.preferences.spoken(label.group.flatMap(model.hottest))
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
