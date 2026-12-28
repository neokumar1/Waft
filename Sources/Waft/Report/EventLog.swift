import Foundation
import OSLog
import WaftCore

/// Moments worth knowing about when something goes wrong.
///
/// An event carries only Waft's own words and numbers, never free text, so nothing
/// personal can reach a problem report this way.
enum Event: Codable, Equatable, Sendable {
    case opened
    case chose(FanMode)
    case fans(FanControlState)
    /// The fans got to the speed that was asked for.
    case arrived(seconds: Double)
    case problem(FanProblem)
    case helper(HelperInstaller.State)
    case helperFailed(code: Int)
    case noStage

    var text: String {
        switch self {
        case .opened: "Waft opened"
        case .chose(let mode): "Chose \(mode.title)"
        case .fans(let state): "Fans: \(state.summary)"
        case .arrived(let seconds): "Fans arrived after \(String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), seconds)) s"
        case .problem(.otherApp): "Problem: another app has the fans"
        case .problem(.refused): "Problem: this Mac refused the change"
        case .problem(.unreachable): "Problem: no answer from the helper"
        case .helper(let state): "Helper: \(state.summary)"
        case .helperFailed(let code): "Helper not installed, error \(code)" + (HelperInstaller.reasons[code].map { " (\($0))" } ?? "")
        case .noStage: "The 3D view didn’t load"
        }
    }
}

extension FanControlState {
    /// For reports, so it stays in English.
    var summary: String {
        switch self {
        case .system: "macOS decides"
        case .waft: "held by Waft"
        case .protecting: "full speed, too hot"
        case .otherApp: "held by another app"
        case .asleep: "Mac asleep"
        case .refused: "refused"
        }
    }
}

extension HelperInstaller.State {
    var summary: String {
        switch self {
        case .unknown: "not checked"
        case .missing: "not installed"
        case .outdated: "from another version"
        case .installed: "installed"
        }
    }
}

/// Keeps the latest events for a report, and hands every one to macOS's own log:
///
///     /usr/bin/log show --last 1h --predicate 'subsystem BEGINSWITH "dev.waft"'
@MainActor
final class EventLog {
    struct Entry: Codable, Equatable, Sendable {
        var date: Date
        var event: Event
    }

    private(set) var entries: [Entry] = []
    private let logger = Logger(subsystem: "dev.waft.Waft", category: "events")

    /// Goes on from where another copy of Waft was. macOS's own log already has these.
    func resume(_ earlier: [Entry]) { entries = earlier + entries }

    func note(_ event: Event) {
        logger.notice("\(event.text, privacy: .public)")
        entries.append(Entry(date: .now, event: event))
        if entries.count > 40 { entries.removeFirst(entries.count - 20) }
    }
}
