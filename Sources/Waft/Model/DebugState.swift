import Foundation
import UniformTypeIdentifiers
import WaftCore
import WaftStage

/// Opens Waft in a chosen state for screenshots and checks, without taking focus
/// or touching the fans. Debug builds only, for example:
///
///     open -n build/Waft.app --env WAFT_SHOW=inside,smart
///     open -n build/Waft.app --env WAFT_MAC=Mac14,13
///
/// The second shows Waft as it looks on another Mac, with this Mac's temperatures and pretend fans.
///
/// Words: inside, inspector, settings, report, prompt, system, smart, manual, max, light, dark,
/// air (draws the fans at full speed), front (draws as often as when Waft is in front), private (hides the computer's name and wallpaper),
/// untested (as on a Mac nobody has confirmed), problem, crashed, works (the messages for those),
/// menubar (no window), menu (the menu's contents in a window), cards (every part's details),
/// small (the smallest window), behind (keeps out of your way, under other windows)
/// and closes (shuts the window after six seconds).
enum DebugState {
    #if DEBUG
    private static let words = Set((ProcessInfo.processInfo.environment["WAFT_SHOW"] ?? "").split(separator: ",").map(String.init))
    private static let model = ProcessInfo.processInfo.environment["WAFT_MAC"]
    static let isOn = !words.isEmpty || model != nil
    static func shows(_ word: String) -> Bool { words.contains(word) }

    static func shown(_ mac: MacIdentity, _ sensors: [Sensor]) -> (MacIdentity, [Sensor]) {
        var mac = mac
        if shows("private") { mac.computerName = "My Mac" }
        guard let model, let body = MacBodies.body(model: model, marketingName: "") else { return (mac, sensors) }
        mac.modelIdentifier = model
        mac.marketingName = UTType(tag: model, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)?.localizedDescription ?? model
        mac.fanCount = body.fanCount
        mac.colorCode = nil
        return (mac, sensors.filter { $0.group != .battery || body.kind == .laptop })
    }

    static func shown(_ fans: [Fan]) -> [Fan] {
        var fans = fans
        if let model, let body = MacBodies.body(model: model, marketingName: "") {
            fans = (0..<body.fanCount).map { Fan(id: $0, rpm: 2150 + 40 * Double($0), minimum: 1200, maximum: 4900) }
        }
        return shows("air") ? fans.map { Fan(id: $0.id, rpm: $0.maximum, minimum: $0.minimum, maximum: $0.maximum) } : fans
    }
    #else
    static let isOn = false
    static func shows(_ word: String) -> Bool { false }
    static func shown(_ mac: MacIdentity, _ sensors: [Sensor]) -> (MacIdentity, [Sensor]) { (mac, sensors) }
    static func shown(_ fans: [Fan]) -> [Fan] { fans }
    #endif
}
