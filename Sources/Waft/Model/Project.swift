import Foundation

/// Where Waft lives. If you publish your own version, change the address here, so that
/// problem reports and update checks go to you.
enum Project {
    static let owner = "neokumar1", repository = "Waft"
    static let page = URL(string: "https://github.com/\(owner)/\(repository)")!
    static let downloads = page.appending(path: "releases/latest")
    static let newestRelease = URL(string: "https://api.github.com/repos/\(owner)/\(repository)/releases/latest")!

    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
}
