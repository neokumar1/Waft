import Foundation
import Testing

/// Settings in a folder of their own. With a plain name instead, every run would leave
/// a file in the Library folder of whoever runs the tests.
///
/// Unchecked, because `UserDefaults` can be used from any thread but doesn't say so to the compiler.
struct TemporarySettings: @unchecked Sendable {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "waft-tests-\(UUID())")
    let defaults: UserDefaults

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = try #require(UserDefaults(suiteName: folder.appending(path: "settings").path))
    }

    func remove() {
        // Changes are saved a little later, which would bring the folder back.
        defaults.synchronize()
        try? FileManager.default.removeItem(at: folder)
    }
}
