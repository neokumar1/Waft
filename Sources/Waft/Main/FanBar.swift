import SwiftUI
import WaftCore

/// The app's one control: who decides how fast the fans run.
struct FanBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            switch model.mode {
            case .smart: CurveEditor().transition(.inTurn)
            case .manual: ManualSliders().transition(.inTurn)
            case .system, .max: EmptyView()
            }
            FanModePicker()
            status
        }
        .padding(18)
        .frame(width: 400)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        // Waits a moment for the old controls to fade. See inTurn.
        .motion(.smooth(duration: 0.3).delay(0.07), value: model.mode)
    }

    private var status: some View {
        VStack(spacing: 3) {
            // Four speeds only fit side by side if they share one unit.
            let isCrowded = model.shownFans.count > 2
            HStack(spacing: isCrowded ? 12 : 16) {
                ForEach(model.shownFans) { fan in
                    let speed = isCrowded && fan.id != model.shownFans.last?.id ? FanNames.number(fan.rpm) : FanNames.speed(fan.rpm)
                    Label { Text(speed).rolling(fan.rpm, text: speed) } icon: { Image(systemName: "fan") }
                        .monospacedDigit()
                        .fixedSize()
                        .accessibilityLabel("\(FanNames.name(fan.id, of: model.shownFans.count)), \(FanNames.speed(fan.rpm))")
                }
            }
            .fontWeight(.medium)
            FanStatusText()
        }
        .font(.callout)
    }
}

enum FanNames {
    static let off = "Off"
    static func number(_ rpm: Double) -> String { rpm < 1 ? off : Int(rpm.rounded()).formatted() }
    static func speed(_ rpm: Double) -> String { rpm < 1 ? off : "\(number(rpm)) rpm" }

    static func name(_ index: Int, of count: Int) -> String {
        switch count {
        case 1: "Fan"
        case 2: index == 0 ? "Left fan" : "Right fan"
        default: "Fan \(index + 1)"
        }
    }
}

struct FanModePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Picker("Fan mode", selection: Binding(get: { model.mode }, set: { model.select($0) })) {
            ForEach(FanMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // Until Waft has looked, it doesn't know whether the helper is there.
        .disabled(model.helper.isWorking || !model.isReady)
    }
}

/// One plain sentence about what's happening, or what went wrong.
struct FanStatusText: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 6) {
            Text(text)
                .foregroundStyle(isTrouble ? .primary : .secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                // One sentence fades into the next.
                .id(text)
                .transition(.opacity)
                .help(isGain ? "The minute before you changed the \(model.fansWord), compared with one after the temperature had settled. Your Mac used about as much power in both." : "")
            // Another app holding the fans is nothing Waft could fix.
            if isTrouble, model.problem != .otherApp { ReportButton().controlSize(.small) }
        }
        .animation(.smooth(duration: 0.2), value: text)
        // Moves with what's around it as one piece, also while one sentence fades into the next.
        .geometryGroup()
    }

    private var isGain: Bool { model.gain.map { text == Self.sentence($0, inFahrenheit: model.preferences.usesFahrenheit) } ?? false }

    /// For example "9° cooler for 2,900 rpm more".
    static func sentence(_ gain: FanGain, inFahrenheit: Bool) -> String {
        let degrees = Int((abs(gain.cooler) * (inFahrenheit ? 1.8 : 1)).rounded())
        let speed = (Int((abs(gain.faster) / 100).rounded()) * 100).formatted()
        return gain.faster > 0 ? "\(degrees)° cooler for \(speed) rpm more" : "\(degrees)° warmer for \(speed) rpm less"
    }

    private var isTrouble: Bool { model.problem != nil || model.helper.failure != nil }

    private var text: String {
        if let problem = model.problem { return problem.message(model.fansWord) }
        if let failure = model.helper.failure { return failure.message }
        if model.isTakingOver { return "Taking over from macOS. This can take a few seconds." }
        if model.control == .protecting { return "Too hot. Running at full speed until it cools." }
        if model.isWindingDown { return "Slowing down, then macOS decides" }
        if let wanted = model.pursuing, wanted.count == model.fans.count {
            let change = zip(wanted, model.fans).map { $0 - $1.rpm }.max { abs($0) < abs($1) } ?? 0
            if abs(change) > 150 { return change > 0 ? "Speeding up…" : "Slowing down…" }
        }
        if let gain = model.gain { return Self.sentence(gain, inFahrenheit: model.preferences.usesFahrenheit) }
        switch model.mode {
        case .system: return "macOS decides"
        case .smart where model.preferences.systemOnBattery && model.isOnBattery: return "macOS decides while on battery"
        case .smart where model.isResting: return "Cool enough for macOS to decide"
        case .smart: return "Follows the temperature"
        case .manual: return "Stays at the speed you set"
        case .max: return "Full speed"
        }
    }
}

struct ManualSliders: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 10) {
            if model.preferences.fansLinked || model.fans.count < 2 {
                slider(0, name: model.fans.count > 1 ? "All fans" : "Fan")
            } else {
                ForEach(Array(model.fans.enumerated()), id: \.element.id) { slider($0.offset, name: FanNames.name($0.element.id, of: model.fans.count)) }
            }
            if model.fans.count > 1 {
                Toggle("Same speed for all fans", isOn: Binding(get: { model.preferences.fansLinked }, set: { model.linkFans($0) }))
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func slider(_ index: Int, name: String) -> some View {
        if model.fans.indices.contains(index), model.manualLevels.indices.contains(index) {
            let fan = model.fans[index]
            let rpm = Int((fan.rpm(atLevel: model.manualLevels[index]) / 10).rounded()) * 10
            VStack(spacing: 4) {
                HStack {
                    Text(name)
                    Spacer()
                    let text = "\(rpm.formatted()) rpm"
                    Text(text).rolling(Double(rpm), text: text).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
                NotchedSlider(name: name, spokenValue: "\(rpm) rpm",
                              level: Binding(get: { model.manualLevels.indices.contains(index) ? model.manualLevels[index] : 0 },
                                             set: { model.setManualLevel($0, fan: index) })) {
                    model.applyManualLevels()
                }
            }
        }
    }
}

/// Temperature along the bottom, fan speed up the side. Drag the points.
struct CurveEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isStill) private var isStill
    @State private var dragging: Int?

    var body: some View {
        @Bindable var preferences = model.preferences
        VStack(spacing: 8) {
            GeometryReader { geometry in
                let size = geometry.size
                ZStack {
                    grid(size)
                    Text("Full speed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.top, 3)
                    curvePath(size).stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    if let temperature = model.hottestCore { now(temperature, size) }
                    ForEach(preferences.curve.points) { handle($0, size) }
                }
            }
            .frame(height: 104)
            .padding(.top, 14)
            .accessibilityRepresentation { spoken }
            HStack {
                Text(model.preferences.format(FanCurve.temperatures.lowerBound))
                Spacer()
                Text("Temperature")
                Spacer()
                Text(model.preferences.format(FanCurve.temperatures.upperBound))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack {
                // On a desktop there's no battery to save.
                if model.hasBattery {
                    Toggle("Use System on battery", isOn: $preferences.systemOnBattery).toggleStyle(.checkbox)
                }
                Spacer()
                if preferences.curve != .standard {
                    Button("Reset") { withAnimation(isStill ? nil : .smooth(duration: 0.3)) { preferences.curve = .standard } }.controlSize(.small)
                }
            }
            .font(.callout)
            .frame(height: model.hasBattery || preferences.curve != .standard ? 20 : 0)
        }
    }

    /// The curve as VoiceOver finds it: each point's temperature and speed, from left to right.
    private var spoken: some View {
        ForEach(model.preferences.curve.points) { point in
            Slider(value: Binding(get: { point.temperature }, set: { model.preferences.curve.move(point.id, temperature: $0, speed: point.speed) }),
                   in: FanCurve.temperatures, step: 1) { Text("Point \(point.id + 1) temperature") }
                .accessibilityValue(model.preferences.spoken(point.temperature))
            Slider(value: Binding(get: { point.speed }, set: { model.preferences.curve.move(point.id, temperature: point.temperature, speed: $0) }),
                   in: 0...1, step: 0.05) { Text("Point \(point.id + 1) fan speed") }
                .accessibilityValue("\(Int((point.speed * 100).rounded())) percent")
        }
    }

    private func x(_ temperature: Double, _ size: CGSize) -> CGFloat {
        let range = FanCurve.temperatures
        return size.width * (temperature.clamped(to: range) - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func y(_ speed: Double, _ size: CGSize) -> CGFloat { size.height * (1 - speed) }

    private func grid(_ size: CGSize) -> some View {
        Path { path in
            for step in 0...4 {
                let y = size.height * CGFloat(step) / 4
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        .stroke(.quaternary, lineWidth: 1)
    }

    private func curvePath(_ size: CGSize) -> Path {
        Path { path in
            let points = model.preferences.curve.points
            guard let first = points.first, let last = points.last else { return }
            path.move(to: CGPoint(x: 0, y: y(first.speed, size)))
            for point in points { path.addLine(to: CGPoint(x: x(point.temperature, size), y: y(point.speed, size))) }
            path.addLine(to: CGPoint(x: size.width, y: y(last.speed, size)))
        }
    }

    /// Where the Mac is on the curve at this moment.
    private func now(_ temperature: Double, _ size: CGSize) -> some View {
        Path { path in
            path.move(to: CGPoint(x: x(temperature, size), y: 0))
            path.addLine(to: CGPoint(x: x(temperature, size), y: size.height))
        }
        .stroke(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    private func handle(_ point: FanCurve.Point, _ size: CGSize) -> some View {
        let place = CGPoint(x: x(point.temperature, size), y: y(point.speed, size))
        let text = "\(model.preferences.format(point.temperature)), \(Int((point.speed * 100).rounded()))%"
        return Circle()
            // White like a slider's knob. The background style lets the line show through on glass.
            .fill(.white)
            .overlay { Circle().strokeBorder(.tint, lineWidth: 3) }
            .frame(width: 16, height: 16)
            .scaleEffect(dragging == point.id ? 1.25 : 1)
            .overlay(alignment: .bottom) {
                if dragging == point.id {
                    Text(text).font(.caption.weight(.medium)).monospacedDigit().fixedSize().offset(y: -22)
                }
            }
            .contentShape(Circle().inset(by: -10))
            .position(place)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local).onChanged { value in
                dragging = point.id
                let range = FanCurve.temperatures
                model.preferences.curve.move(
                    point.id,
                    temperature: (range.lowerBound + (range.upperBound - range.lowerBound) * value.location.x / size.width).rounded(),
                    speed: 1 - value.location.y / size.height)
            }.onEnded { _ in dragging = nil })
            .motion(.snappy(duration: 0.15), value: dragging)
            .focusable()
            .onMoveCommand { move(point, $0) }
    }

    private func move(_ point: FanCurve.Point, _ direction: MoveCommandDirection) {
        let (temperature, speed): (Double, Double) = switch direction {
        case .left: (-1, 0)
        case .right: (1, 0)
        case .up: (0, 0.05)
        case .down: (0, -0.05)
        @unknown default: (0, 0)
        }
        model.preferences.curve.move(point.id, temperature: point.temperature + temperature, speed: point.speed + speed)
    }
}

/// Asked once, the first time someone picks a mode that changes the fans.
struct FanPrompt: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var needsHelper: Bool { model.helper.state != .installed }

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "fan").font(.system(size: 44, weight: .light)).foregroundStyle(.tint).accessibilityHidden(true)
            Text(model.helper.state == .outdated ? "Update the fan helper" : "Allow Waft to control the \(model.fansWord)?")
                .font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            FanPermission()
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Not Now", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(needsHelper ? (model.helper.state == .outdated ? "Update Helper…" : "Install Helper…") : "Continue") { Task { await model.allowFanControl() } }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(.top, 6)
        }
        .padding(28)
        .frame(width: 380)
    }
}

/// What someone should know before Waft touches the fans.
struct FanPermission: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.helper.state != .installed {
            Text("""
            macOS only lets an administrator do this, so Waft installs a small helper. \
            It can only control the \(model.fansWord), and macOS takes over again whenever Waft quits.
            """)
            .foregroundStyle(.secondary)
        }
        if model.needsNotice, let mac = model.mac {
            Text("""
            Nobody has confirmed yet that this works on a \(mac.marketingName). \
            If the \(model.fansWord) \(mac.fanCount == 1 ? "doesn’t" : "don’t") do what you expect, choose System and macOS takes over again.
            """)
        }
    }
}
