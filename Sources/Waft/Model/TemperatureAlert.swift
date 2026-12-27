import Foundation
import UserNotifications

/// One notification when the chip stays hot, then quiet until it has cooled.
@MainActor
final class TemperatureAlert {
    private var hotSince: Date?
    private var hasNotified = false

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func update(temperature: Double?, preferences: Preferences) {
        guard preferences.alertEnabled, let temperature else { hotSince = nil; return }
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
        content.body = "The chip has been above \(preferences.format(preferences.alertTemperature)) for \(preferences.alertSeconds) seconds. It’s now \(preferences.format(temperature))."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "hot", content: content, trigger: nil))
    }
}
