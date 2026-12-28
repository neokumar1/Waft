import AppKit
import WaftCore

/// Gives back the memory of the 3D view.
///
/// Apple's 3D engine keeps about 300 MB until its app quits, which is a lot for a menu bar item.
/// So a minute after the last window closes, Waft opens a fresh copy of itself and hands over what it
/// knows. The fresh copy then asks this one to quit, as whichever was opened last always does.
struct QuietRestart {
    static let wait = Duration.seconds(60)

    /// Whether there's anything to give back.
    private(set) var isHeavy = false
    private var quietSince: ContinuousClock.Instant?

    mutating func windowOpened() { isHeavy = true }
    /// One try per window. If the fresh copy didn't start, this one simply goes on.
    mutating func tried() { isHeavy = false }

    /// Whether nobody has needed Waft for a minute without a break.
    mutating func isDue(isQuiet: Bool, after wait: Duration = wait, now: ContinuousClock.Instant = .now) -> Bool {
        guard isHeavy, isQuiet else {
            quietSince = nil
            return false
        }
        let since = quietSince ?? now
        quietSince = since
        return now - since >= wait
    }
}

/// What the fresh copy has to know to go on as if nothing had happened.
struct Handover: Codable, Equatable {
    var samples: [Sample]
    /// The highest temperature of each sensor, by its key.
    var highs: [UInt32: Double]
    var events: [EventLog.Entry]
    /// A newer version of Waft, if one was found.
    var newer: String?

    private static let flag = "--continued"
    @MainActor static let isExpected = CommandLine.arguments.contains(flag)

    /// In a folder that only this user can open.
    static let file = FileManager.default.temporaryDirectory.appending(path: "\(Bundle.main.bundleIdentifier ?? "waft").handover")

    /// Reads it once. Whatever happens, the file is gone afterwards.
    static func take(from file: URL = file) -> Handover? {
        defer { try? FileManager.default.removeItem(at: file) }
        return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Handover.self, from: $0) }
    }

    func save(to file: URL = file) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        try? FileManager.default.removeItem(at: file)
        return FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// Opens the fresh copy in the background. This one keeps running until it's asked to quit.
    @MainActor func start() async {
        guard save() else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.arguments = [Self.flag]
        do { _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) }
        catch { try? FileManager.default.removeItem(at: Self.file) }
    }
}
