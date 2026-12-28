import Foundation
import Observation

/// A version number such as 0.9.1. Anything else isn't one.
struct Version: Comparable, CustomStringConvertible, Sendable {
    let parts: [Int]

    /// Accepts "0.9.1" and "v0.9.1".
    init?(_ text: String) {
        let numbers = (text.hasPrefix("v") ? text.dropFirst() : text[...]).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...4).contains(numbers.count), numbers.allSatisfy({ $0 ?? -1 >= 0 }) else { return nil }
        parts = numbers.compactMap { $0 }
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    private func part(_ index: Int) -> Int { index < parts.count ? parts[index] : 0 }

    static func == (a: Version, b: Version) -> Bool { (0..<4).allSatisfy { a.part($0) == b.part($0) } }
    static func < (a: Version, b: Version) -> Bool {
        for index in 0..<4 where a.part(index) != b.part(index) { return a.part(index) < b.part(index) }
        return false
    }
}

/// Asks GitHub for the number of the newest version. This is the only time Waft uses the
/// internet, and it happens only when someone asks for it or turns it on in Settings.
@MainActor @Observable
final class UpdateChecker {
    enum State: Equatable { case unknown, checking, current, available(Version), failed }

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private(set) var state = State.unknown
    @ObservationIgnored private let installed: Version?
    @ObservationIgnored private let fetch: Fetch

    var newer: Version? { if case .available(let version) = state { version } else { nil } }

    init(installed: String = Project.version, fetch: @escaping Fetch = UpdateChecker.ask) {
        self.installed = Version(installed)
        self.fetch = fetch
    }

    /// What another copy of Waft found.
    func resume(_ version: String?) {
        if let version = version.flatMap(Version.init), let installed, version > installed { state = .available(version) }
    }

    func check() async {
        guard state != .checking else { return }
        let before = state
        state = .checking
        struct Release: Decodable { var tag_name: String }
        guard let installed, let (data, response) = try? await fetch(Self.request), (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data), let newest = Version(release.tag_name)
        else {
            // Being offline doesn't undo what an earlier check found.
            if case .available = before { state = before } else { state = .failed }
            return
        }
        state = newest > installed ? .available(newest) : .current
    }

    /// Says only "Waft", where the system would add its own version.
    static let request: URLRequest = {
        var request = URLRequest(url: Project.newestRelease, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Waft", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        return request
    }()

    /// Without cookies or anything else kept between checks.
    private nonisolated static func ask(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }
}
