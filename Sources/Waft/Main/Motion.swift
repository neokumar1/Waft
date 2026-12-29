import SwiftUI
import WaftStage

extension EnvironmentValues {
    /// Whether things should change without moving: with Reduce Motion on in System Settings, or
    /// while nobody can see the window.
    @MainActor var isStill: Bool { accessibilityReduceMotion || isCovered || DebugState.shows("still") }

    /// Whether other windows hide all of this one.
    var isCovered: Bool {
        get { self[IsCovered.self] }
        set { self[IsCovered.self] = newValue }
    }
    private struct IsCovered: EnvironmentKey { static let defaultValue = false }
}

/// Animates changes to a value, unless the Mac is set to reduce motion.
private struct Motion<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value
    @Environment(\.isStill) private var isStill

    func body(content: Content) -> some View { content.animation(isStill ? nil : animation, value: value) }
}

/// Rolls the digits that change, like a counter, and leaves the others alone.
struct RollingNumber: ViewModifier {
    let value: Double
    let text: String
    var savesMemory = LightMode.isSmallMac
    @Environment(\.isStill) private var isStill

    func body(content: Content) -> some View {
        content
            .contentTransition(isStill ? .identity : .numericText(value: value))
            .animation(isStill ? nil : .smooth(duration: 0.35), value: text)
            // macOS keeps a picture of every digit in every size it has on its way, after a while 120 MB of them. This way it keeps
            // none, but the digits look a little thinner while they roll. So it's only for Macs where that memory counts.
            .environment(\.contentTransitionAddsDrawingGroup, savesMemory)
            // Without this, the number leaves its row behind when the row moves while it rolls.
            .geometryGroup()
    }
}

extension Animation {
    /// For whatever moves together with the 3D Mac. It's on the same spring as the camera.
    static let stage = Animation.spring(duration: CameraRig.response, bounce: 0)
}

extension AnyTransition {
    /// For controls that make room for themselves: the old ones are gone before the space
    /// closes, and the new ones appear once it's open, so nothing passes over its neighbours.
    static var inTurn: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.22)), removal: .opacity.animation(.easeOut(duration: 0.08)))
    }

    /// For things that belong together: they appear one after another and go all at once.
    static func following(_ others: Int) -> AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(Double(others) * 0.04)), removal: .opacity.animation(.easeOut(duration: 0.12)))
    }
}

extension View {
    /// Use this instead of `animation(_:value:)` for anything that moves or changes size.
    func motion(_ animation: Animation, value: some Equatable) -> some View { modifier(Motion(animation: animation, value: value)) }

    /// - Parameters:
    ///   - value: Decides which way the digits roll.
    ///   - text: What's shown. Nothing rolls while it stays the same.
    func rolling(_ value: Double, text: String) -> some View { modifier(RollingNumber(value: value, text: text)) }
}
