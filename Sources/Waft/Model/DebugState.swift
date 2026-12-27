import Foundation

/// Opens Waft in a chosen state for screenshots and checks, without taking focus
/// or touching the fans. Debug builds only, for example:
///
///     open -n build/Waft.app --env WAFT_SHOW=inside,smart
///
/// Words: inside, inspector, settings, report, prompt, system, smart, manual, max, light, dark,
/// air (draws the fans at full speed), front (draws as often as when Waft is in front), private (hides the computer's name and wallpaper),
/// untested (as on a Mac nobody has confirmed), problem, crashed, works (the messages for those),
/// menubar (no window), menu (the menu's contents in a window), cards (every part's details)
/// and closes (shuts the window after six seconds).
enum DebugState {
    #if DEBUG
    private static let words = Set((ProcessInfo.processInfo.environment["WAFT_SHOW"] ?? "").split(separator: ",").map(String.init))
    static let isOn = !words.isEmpty
    static func shows(_ word: String) -> Bool { words.contains(word) }
    #else
    static let isOn = false
    static func shows(_ word: String) -> Bool { false }
    #endif
}
