import SwiftUI
import WaftCore

/// A few short steps for someone who has just installed Waft, in the place of the fan control.
/// The Mac above them is the real one, so there's something to try while reading.
struct WelcomeCard: View {
    private enum Step { case installer, mac, fans, choices }

    let stage: StageModel
    @Environment(AppModel.self) private var model
    @Environment(\.isStill) private var isStill
    @State private var index = DebugState.shows("step3") ? 2 : DebugState.shows("step2") ? 1 : 0
    private static let width: CGFloat = 460

    private var steps: [Step] {
        if InstallerCleanup.isRunningFromInstaller { return [.installer] }
        return model.hasFans ? [.mac, .fans, .choices] : [.mac, .choices]
    }

    var body: some View {
        let current = min(index, steps.count - 1)
        VStack(spacing: 18) {
            // Side by side, so they always slide the way you're going, even if you turn back halfway.
            HStack(alignment: .top, spacing: 0) {
                ForEach(Array(steps.enumerated()), id: \.element) { place, step in
                    page(step)
                        .padding(.horizontal, 28)
                        .frame(width: Self.width)
                        .opacity(place == current ? 1 : 0)
                        .disabled(place != current)
                        .accessibilityHidden(place != current)
                }
            }
            // Without this, the words on a button slide ahead of the button.
            .geometryGroup()
            .offset(x: -CGFloat(current) * Self.width)
            .frame(width: Self.width, alignment: .leading)
            .animation(isStill ? .easeOut(duration: 0.2) : .smooth(duration: 0.4), value: current)
            buttons(for: steps[current], at: current).padding(.horizontal, 20)
        }
        .padding(.top, 24)
        .padding(.bottom, 20)
        .frame(width: Self.width)
        .clipShape(.rect(cornerRadius: 28))
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Welcome to Waft")
    }

    // MARK: - Pages

    @ViewBuilder
    private func page(_ step: Step) -> some View {
        switch step {
        case .installer:
            text("First, drag Waft to Applications", """
            This copy is still in its installer. Quit it, drag Waft onto the Applications folder in the \
            installer’s window, and open it from there. \(model.hasFans ? "Fan control and opening at login need" : "Opening at login needs") it there.
            """)
        case .mac:
            VStack(spacing: 14) {
                text("Meet your Mac", Self.introduction(family, fans: model.mac?.fanCount ?? 0, isMoving: model.fans.contains { $0.rpm > 0 }))
                Button(stage.insideTitle) { stage.toggleInside() }.disabled(!stage.isLive)
            }
        case .fans:
            VStack(spacing: 10) {
                Text(isReady ? "Fan control is ready" : "Control the \(model.fansWord) yourself?").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if let failure = model.helper.failure {
                    Text(failure.message).foregroundStyle(.secondary)
                } else if isReady {
                    Text("Choose Smart, Manual or Max whenever you like. System gives the \(model.fansWord) back to macOS.").foregroundStyle(.secondary)
                } else {
                    FanPermission()
                }
            }
            .modifier(Words())
        case .choices:
            VStack(spacing: 14) {
                text("Make it yours", "You can change all of this later in Settings.")
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Show in menu bar", selection: Bindable(model.preferences).menuBar) {
                        ForEach(MenuBarContent.choices(hasFans: model.hasFans)) { Text($0.title).tag($0) }
                    }
                    .onChange(of: model.preferences.menuBar) { model.updateMenuBar() }
                    MenuBarToggle()
                    LoginToggle()
                }
                .fixedSize()
            }
        }
    }

    static func introduction(_ family: String, fans: Int, isMoving: Bool) -> String {
        let air = switch fans {
        case 0: ". It has no fan to control, but you can see how warm it gets inside."
        case 1 where isMoving: ", with the air its fan is moving right now."
        case _ where isMoving: ", with the air its fans are moving right now."
        default: "."
        }
        return "This is your \(family)\(air) Drag to turn it."
    }

    private func text(_ title: String, _ words: String) -> some View {
        VStack(spacing: 10) {
            Text(title).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(words).foregroundStyle(.secondary)
        }
        .modifier(Words())
    }

    private struct Words: ViewModifier {
        func body(content: Content) -> some View {
            content.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "MacBook Pro" rather than "MacBook Pro (16-inch, 2021)".
    private var family: String { model.mac?.marketingName.split(separator: " (").first.map(String.init) ?? "Mac" }
    private var isReady: Bool { model.helper.state == .installed && !model.needsNotice }

    // MARK: - Buttons

    private func buttons(for step: Step, at current: Int) -> some View {
        ZStack {
            if steps.count > 1 {
                HStack(spacing: 7) {
                    ForEach(steps.indices, id: \.self) { Circle().fill(.primary.opacity($0 == current ? 0.7 : 0.2)).frame(width: 6, height: 6) }
                }
                .accessibilityElement()
                .accessibilityLabel("Step \(current + 1) of \(steps.count)")
            }
            HStack {
                if current > 0 { Button("Back") { index = current - 1 } }
                Spacer()
                switch step {
                case .installer:
                    Button("Not Now") { model.finishWelcome() }.keyboardShortcut(.cancelAction)
                    Button("Quit Waft") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction)
                case .mac:
                    Button("Skip") { model.finishWelcome() }.keyboardShortcut(.cancelAction)
                    Button("Continue") { index = current + 1 }.keyboardShortcut(.defaultAction)
                case .fans where isReady:
                    Button("Continue") { index = current + 1 }.keyboardShortcut(.defaultAction)
                case .fans:
                    Button("Later") { index = current + 1 }.keyboardShortcut(.cancelAction)
                    Button("Set Up…") {
                        Task {
                            await model.allowFanControl()
                            if isReady { index = current + 1 }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.isReady)
                case .choices:
                    Button("Done") { model.finishWelcome() }.keyboardShortcut(.defaultAction)
                }
            }
            .disabled(model.helper.isWorking)
        }
        .controlSize(.large)
    }
}
