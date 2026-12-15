import Foundation
import UserNotifications

/// Delivers unobtrusive macOS notifications only when recording encounters a stuck queue or engine error.
/// Safely no-ops when launched as a bare SwiftPM executable without an `.app` bundle identifier.
@MainActor
final class NotificationManager {
    static let shared = NotificationManager()
    private var lastAlertKey: String?
    private var lastAlertDate: Date = .distantPast

    private var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil
    }

    func requestAuthorizationIfAvailable() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notifyAlertIfNeeded(key: String, title: String, body: String) {
        guard isAvailable else { return }
        // Avoid spamming the same alert more than once per 30 minutes.
        if lastAlertKey == key && Date().timeIntervalSince(lastAlertDate) < 1800 {
            return
        }
        lastAlertKey = key
        lastAlertDate = Date()

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "ccrec.\(key)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
