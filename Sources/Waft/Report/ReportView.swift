import SwiftUI

/// Shows exactly what a report holds before anything leaves the Mac.
struct ReportView: View {
    static let window = "report"

    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var report: ProblemReport?
    @State private var what = ""
    @State private var hasCopied = false
    @State private var needsPaste = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(kind == .problem ? "What went wrong?" : "Anything to add?") {
                    TextField(text: $what, prompt: Text(hint), axis: .vertical) { Text(kind.title) }
                        .labelsHidden()
                        .lineLimit(4...6)
                }
                Section {
                    ScrollView {
                        Text(report?.details ?? "")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    // Cuts a line in half, so it's plain that there's more.
                    .frame(height: 202)
                    .scrollIndicatorsFlash(onAppear: true)
                } header: {
                    Text("Waft adds this")
                } footer: {
                    Text("Never your name, your computer’s name, files, or other apps.").foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack(alignment: .firstTextBaseline) {
                Text(needsPaste ? "The rest is on your clipboard. Click the form and press ⌘V." : "Reports are public on GitHub, where you need a free account. You can change anything before you post.")
                    .font(.callout)
                    .foregroundStyle(needsPaste ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(hasCopied ? "Copied" : "Copy") { copyAll() }
                Button("Open GitHub…") { open() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
            .disabled(report == nil)
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .navigationTitle(kind.title)
        .task(id: model.reportRequest) {
            needsPaste = false
            report = await model.report()
            // The Mac may still be introducing itself if this is the first window.
            while report == nil, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                report = await model.report()
            }
        }
        // The next report is about something else.
        .onDisappear { what = "" }
    }

    private var kind: ProblemReport.Kind { model.reportRequest.kind }

    private var hint: String {
        switch kind {
        case .problem: "What did you do, and what happened?"
        case .macWorks: model.mac?.fanCount == 2 ? "For example, which side got louder when you raised only the left fan"
            : "For example, whether you could hear the \(model.fansWord) speed up when you chose Max"
        }
    }

    private func open() {
        guard let form = report?.form(what: what) else { return }
        if let rest = form.clipboard { copy(rest) }
        needsPaste = form.clipboard != nil
        openURL(form.link)
    }

    private func copyAll() {
        guard let report else { return }
        copy(report.text(what: what))
        hasCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            hasCopied = false
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

extension ProblemReport.Kind {
    var title: String {
        switch self {
        case .problem: "Report a Problem"
        case .macWorks: "Tell Us About This Mac"
        }
    }
}

/// Opens the report window from wherever something went wrong.
struct ReportButton: View {
    var title = "Report a Problem…"
    var kind = ProblemReport.Kind.problem
    var action: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(title) {
            model.askForReport(kind)
            openWindow(id: ReportView.window)
            NSApp.activate()
            action()
        }
    }
}

/// One sentence, one thing to do about it, and a way to be left alone.
struct InvitationBar: View {
    @Environment(\.isStill) private var isStill
    @Environment(AppModel.self) private var model

    var body: some View {
        if let invitation = model.invitation {
            HStack(spacing: 12) {
                switch invitation {
                case .crashed:
                    Text("Waft quit unexpectedly last time.")
                    ReportButton(title: "Report…") { model.dismissInvitation() }
                case .helperCrashed:
                    Text("The fan helper stopped unexpectedly.")
                    ReportButton(title: "Report…") { model.dismissInvitation() }
                case .macWorks:
                    Text("The \(model.fansWord) responded. You’re one of the first with this Mac.")
                    ReportButton(title: "Tell Us…", kind: .macWorks) { model.dismissInvitation() }
                }
                Button("Dismiss", systemImage: "xmark") { model.dismissInvitation() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
            }
            .font(.callout)
            .padding(.leading, 18)
            .padding(.trailing, 14)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
            .transition(isStill ? .opacity : .opacity.combined(with: .offset(y: 8)))
        }
    }
}
