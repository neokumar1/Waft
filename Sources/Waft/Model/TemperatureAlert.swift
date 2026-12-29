import Foundation
import UserNotifications

/// One notification when the chip stays hot, then quiet until it has cooled.
@MainActor
final class TemperatureAlert {
    private var hotSince: Date?
    private var hasNotified = false
    /// True from the first hot reading until the Mac has cooled.
    var isWatching: Bool { hotSince != nil || hasNotified }

    /// Nil without an app bundle, as with `swift run`, where merely asking for it would crash.
    static var center: UNUserNotificationCenter? { Bundle.main.bundleIdentifier == nil ? nil : .current() }

    static func requestPermission() async -> Bool {
        (try? await center?.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func update(temperature: Double?, preferences: Preferences) {
        guard preferences.alertEnabled else { (hotSince, hasNotified) = (nil, false); return }
        guard let temperature else { hotSince = nil; return }
        if temperature < preferences.alertTemperature {
            hotSince = nil
            if temperature < preferences.alertTemperature - 5 { hasNotified = false }
            return
        }
        let start = hotSince ?? .now
        hotSince = start
        guard !hasNotified, Date.now.timeIntervalSince(start) >= Double(preferences.alertSeconds) else { return }
        hasNotified = true
        let content = UNMutableNotificationContent()
        content.title = "Your Mac is running hot"
        content.body = "The chip has been above \(preferences.format(preferences.alertTemperature)) for \(Duration.seconds(preferences.alertSeconds).formatted(.units(width: .wide))). It’s now \(preferences.format(temperature))."
        content.sound = .default
        Self.center?.add(UNNotificationRequest(identifier: "hot", content: content, trigger: nil))
    }
}
