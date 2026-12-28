import Foundation
import WaftCore

/// Everything Waft adds to a report, and nothing more.
///
/// Waft never sends this anywhere. The person sees the exact text, then posts it
/// on GitHub themselves. It must never hold the computer's name, the user's name,
/// a serial number, file paths or the names of other apps; a test checks that.
struct ProblemReport: Sendable {
    enum Kind: Sendable { case problem, macWorks }

    var kind = Kind.problem
    var mac: MacIdentity
    var system = MacIdentity.macOSVersion
    var mode: FanMode
    var control: FanControlState
    var helper: HelperInstaller.State
    var fans: [Fan]
    var sensors: [Sensor]
    var temperatures: [FourCC: Double]
    var events: [EventLog.Entry]
    var crash: CrashSummary?

    var details: String {
        [about, fanLines, temperatureLines, eventLines, crashLines]
            .filter { !$0.isEmpty }
            .map { $0.joined(separator: "\n") }
            .joined(separator: "\n\n")
    }

    private var about: [String] {
        ["Waft \(Project.version) (\(Project.build)), macOS \(system)",
         "\(mac.marketingName), \(mac.modelIdentifier)",
         "\(mac.chip), \(mac.cpuCores) CPU cores, \(mac.gpuCores.map(String.init) ?? "unknown") GPU cores, \(mac.memoryGB) GB"]
    }

    private var fanLines: [String] {
        guard mac.fanCount > 0 else { return ["No fans"] }
        return ["Fan mode \(mode.title), \(control.summary), helper \(helper.summary)"]
            + fans.map { "Fan \($0.id + 1): \(Int($0.rpm)) rpm, range \(Int($0.minimum)) to \(Int($0.maximum))" }
            + (fans.count == mac.fanCount ? [] : ["\(fans.count) of \(mac.fanCount) \(mac.fanCount == 1 ? "fan" : "fans") can be read"])
    }

    /// The hardware's own names, because those are what a contributor needs to fix one.
    private var temperatureLines: [String] {
        func readings(_ sensors: [Sensor]) -> String {
            sensors.map { "\($0.key) \(temperatures[$0.key].map { String(Int($0.rounded())) } ?? "none")" }.joined(separator: " ")
        }
        let named = SensorGroup.allCases.compactMap { group -> String? in
            let found = sensors.filter { $0.group == group && $0.isNamed }
            return found.isEmpty ? nil : "\(group.rawValue): \(readings(found))"
        }
        let unnamed = sensors.filter { !$0.isNamed }
        // Without a name for the chip's sensors, these are what the fans follow.
        let vital = unnamed.filter { $0.group != .other }
        return ["Temperatures in °C"] + named
            + (vital.isEmpty ? [] : ["unnamed cpu and gpu: \(readings(vital))"])
            + (unnamed.count > vital.count ? ["\(unnamed.count - vital.count) more without a name"] : [])
    }

    private var eventLines: [String] {
        events.suffix(15).map { "\(Self.time.string(from: $0.date)) \($0.event.text)" }
    }

    private var crashLines: [String] {
        guard let crash else { return [] }
        return ["\(crash.process) \(crash.version) crashed on \(Self.day.string(from: crash.date))", crash.kind] + crash.steps
    }

    private static let time = formatter("HH:mm:ss"), day = formatter("d MMM 'at' HH:mm")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    // MARK: - GitHub

    /// The filled-in form, and whatever has to travel on the clipboard because the link would get too long.
    func form(what: String) -> (link: URL, clipboard: String?) {
        let paste = "Press ⌘V here to paste the details. Waft has copied them."
        if let link = link(what: what, details: details) { return (link, nil) }
        if let link = link(what: what, details: paste) { return (link, details) }
        return (link(what: "Press ⌘V here to paste your report. Waft has copied it.", details: "Included above") ?? Project.page, text(what: what))
    }

    func text(what: String) -> String {
        [what, details].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// GitHub refuses links much longer than this. Someone who isn't signed in goes through a
    /// login page whose own address contains this one, encoded a second time, so that's what counts.
    static let longestLink = 6000

    /// The names match the fields in .github/ISSUE_TEMPLATE. Nil when the link would be too long.
    private func link(what: String, details: String) -> URL? {
        let title = switch kind {
        case .problem: String(what.prefix { !$0.isNewline }.prefix(70))
        case .macWorks: "Works on \(mac.marketingName)"
        }
        let fields = [("template", kind == .problem ? "problem.yml" : "mac.yml"), ("title", title), ("what", what), ("details", details)]
        let query = fields.filter { !$0.1.isEmpty }.map { "\($0.0)=\(Self.encode($0.1))" }.joined(separator: "&")
        let link = "\(Project.page)/issues/new?\(query)"
        return Self.encode(link).utf8.count > Self.longestLink ? nil : URL(string: link)
    }

    /// Encodes everything but the plainest characters. `URLComponents` would leave "+", which GitHub reads as a space.
    private static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
}
