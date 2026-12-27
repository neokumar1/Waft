import Foundation

/// The technical part of a crash report that macOS wrote about Waft or its helper.
///
/// The whole file also holds folder names and codes that identify the Mac, so only
/// the parts listed here are ever read out of it.
struct CrashSummary: Equatable, Sendable {
    var date: Date
    /// "Waft" or "dev.waft.helper".
    var process: String
    var version: String
    /// For example "EXC_BREAKPOINT SIGTRAP".
    var kind: String
    /// Where the program was, innermost first. For example "Waft: AppModel.tick() + 120".
    var steps: [String]

    /// Where macOS puts them: the app's in your own Library, the helper's in the Mac's.
    static let folders = [URL.libraryDirectory, URL(filePath: "/Library")].map { $0.appending(path: "Logs/DiagnosticReports") }

    /// The newest one. A week is long enough to come back and report it.
    static func latest(in folders: [URL] = folders, since oldest: Date = .now.addingTimeInterval(-7 * 86_400)) -> CrashSummary? {
        let files = folders.flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        }
        let ours = files.compactMap { file -> (URL, Date)? in
            guard file.pathExtension == "ips", names.contains(where: { file.lastPathComponent.hasPrefix($0 + "-") }),
                  let date = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, date > oldest
            else { return nil }
            return (file, date)
        }
        for (file, date) in ours.sorted(by: { $0.1 > $1.1 }) {
            if let data = try? Data(contentsOf: file), let summary = CrashSummary(data: data, date: date) { return summary }
        }
        return nil
    }

    private static let names = ["Waft", "dev.waft.helper"]

    /// The file is one line of JSON about the app, then a second JSON document about the crash.
    init?(data: Data, date: Date) {
        struct Header: Decodable {
            var app_name: String
            var app_version: String?
            var build_version: String?
            var bug_type: String?
        }
        struct Body: Decodable {
            struct Failure: Decodable { var type: String?; var signal: String? }
            struct Thread: Decodable { var frames: [Frame]? }
            struct Frame: Decodable { var imageIndex: Int?; var imageOffset: Int?; var symbol: String?; var symbolLocation: Int? }
            struct Image: Decodable { var name: String? }
            var exception: Failure?
            var faultingThread: Int?
            var threads: [Thread]?
            var usedImages: [Image]?
        }
        guard let newline = data.firstIndex(of: UInt8(ascii: "\n")),
              let header = try? JSONDecoder().decode(Header.self, from: data[..<newline]),
              Self.names.contains(header.app_name),
              let body = try? JSONDecoder().decode(Body.self, from: data[data.index(after: newline)...]),
              let failure = body.exception
        else { return nil }
        self.date = date
        process = header.app_name
        version = [header.app_version, header.build_version.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        kind = [failure.type, failure.signal].compactMap { $0 }.joined(separator: " ")
        let threads = body.threads ?? []
        let index = body.faultingThread ?? 0
        let frames = threads.indices.contains(index) ? threads[index].frames ?? [] : []
        steps = frames.prefix(12).map { frame in
            let images = body.usedImages ?? []
            let image = frame.imageIndex.flatMap { images.indices.contains($0) ? images[$0].name : nil } ?? "?"
            let place = frame.symbol.map { "\($0) + \(frame.symbolLocation ?? 0)" } ?? "+ \(frame.imageOffset ?? 0)"
            return "\(image): \(place)"
        }
    }
}
