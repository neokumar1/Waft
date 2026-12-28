import Foundation

public enum HelperInfo {
    public static let label = "dev.waft.helper"
    public static let binaryPath = "/Library/PrivilegedHelperTools/dev.waft.helper"
    public static let plistPath = "/Library/LaunchDaemons/dev.waft.helper.plist"
    /// The helper gives fans back to macOS if the app goes quiet for this long.
    public static let contactTimeout: TimeInterval = 10
}

/// Who is in charge of the fans, as the helper sees it.
public enum FanControlState: String, Codable, Sendable {
    /// macOS decides. The normal state.
    case system
    /// Waft's requested speeds are in effect.
    case waft
    /// Too hot, so the helper is running the fans flat out regardless of the request.
    case protecting
    /// Something else is setting the fans. Waft makes no changes.
    case otherApp
    /// The Mac is going to sleep.
    case asleep
    /// This Mac refused the change.
    case refused
}

public struct HelperReply: Codable, Equatable, Sendable {
    public var state: FanControlState

    public init(state: FanControlState) { self.state = state }

    public var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }
    public init?(data: Data) {
        guard let reply = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = reply
    }
}

/// Everything the root helper can be asked to do.
@objc public protocol FanHelperProtocol {
    func status(reply: @escaping @Sendable (Data) -> Void)
    /// Holds each fan at a speed. Must be repeated at least every `contactTimeout` seconds.
    func setSpeeds(_ rpm: [Double], reply: @escaping @Sendable (Data) -> Void)
    func returnToSystem(reply: @escaping @Sendable (Data) -> Void)
    /// Makes room for another version of the helper, if it comes from the same place and isn't older.
    func update(to program: Data, reply: @escaping @Sendable (Bool) -> Void)
}
