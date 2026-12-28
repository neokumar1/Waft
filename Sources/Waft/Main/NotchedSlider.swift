import AppKit
import SwiftUI
import WaftCore

/// Fan speed with five marked stops. It catches gently on each one, with a tap from the
/// trackpad, but every speed in between can still be chosen.
struct NotchedSlider: View {
    let name: String
    let spokenValue: String
    @Binding var level: Double
    /// Called when a choice is final: the drag ended, or a stop was picked directly.
    let commit: () -> Void

    /// Half the slider's knob. The first and last stop sit this far in from the ends.
    private static let inset: CGFloat = 10
    @State private var isDragging = false
    @Environment(\.isStill) private var isStill
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 2) {
            Slider(value: Binding(get: { level }, set: { move(to: $0) })) { Text(name) } onEditingChanged: { isEditing in
                isDragging = isEditing
                if !isEditing { commit() }
            }
            .labelsHidden()
            .overlay { if contrast == .increased, !isDragging { knobEdge } }
            .accessibilityValue(spokenValue)
            .accessibilityAdjustableAction { step(up: $0 == .increment) }
            .onKeyPress(.leftArrow) { step(up: false); return .handled }
            .onKeyPress(.rightArrow) { step(up: true); return .handled }
            stops
        }
    }

    /// The knob is white with a faint shadow, which is hard to see on a light background.
    private var knobEdge: some View {
        GeometryReader { geometry in
            Capsule().strokeBorder(.primary, lineWidth: 1)
                .frame(width: Self.inset * 2, height: 16)
                .position(x: Self.inset + (geometry.size.width - Self.inset * 2) * level, y: geometry.size.height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var stops: some View {
        GeometryReader { geometry in
            let span = geometry.size.width - Self.inset * 2
            ForEach(FanNotch.levels, id: \.self) { stop in
                let isHere = abs(level - stop) < 0.001
                Button { pick(stop) } label: {
                    VStack(spacing: 2) {
                        Capsule().frame(width: 2, height: 5)
                        Text(title(stop)).font(.caption).fontWeight(isHere ? .semibold : .regular).fixedSize()
                            // Keeps the longest label inside the control's edge.
                            .offset(x: stop == 0 ? 11 : 0)
                    }
                    .foregroundStyle(isHere ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 48)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .position(x: Self.inset + span * stop, y: geometry.size.height / 2)
                // VoiceOver and the keyboard already step between stops on the slider itself.
                .accessibilityHidden(true)
            }
        }
        .frame(height: 22)
    }

    private func title(_ stop: Double) -> String {
        switch stop {
        case 0: "Slowest"
        case 1: "Full"
        default: "\(Int(stop * 100))%"
        }
    }

    private func move(to raw: Double) {
        let next = FanNotch.snapped(raw)
        guard next != level else { return }
        if isDragging, FanNotch.isOn(next) {
            // Felt on Force Touch trackpads. Other Macs and mice simply ignore it.
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        level = next
    }

    private func pick(_ stop: Double) {
        withAnimation(isStill ? nil : .snappy(duration: 0.2)) { level = stop }
        commit()
    }

    private func step(up: Bool) { pick(FanNotch.next(from: level, up: up)) }
}
