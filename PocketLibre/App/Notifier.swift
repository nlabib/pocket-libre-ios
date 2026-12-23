import Foundation
import UserNotifications

/// Tells the user about recordings that came in while the app wasn't open.
enum Notifier {
    static func askPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func recordingsArrived(_ count: Int, willProcess: Bool) {
        let content = UNMutableNotificationContent()
        content.title = count == 1 ? "New recording from your Pocket" : "\(count) new recordings from your Pocket"
        content.body = willProcess ? "Open the app to transcribe and summarize." : "Saved on this iPhone."
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
