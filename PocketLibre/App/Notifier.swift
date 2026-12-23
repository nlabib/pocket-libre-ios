import Foundation
import UserNotifications

/// Tells the user about recordings that came in while the app wasn't open.
enum Notifier {
    static func askPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func recordingsArrived(_ count: Int, willProcess: Bool) {
        post(count == 1 ? "New recording from your Pocket" : "\(count) new recordings from your Pocket",
             willProcess ? "Tap to start on it now. Once it's going you can lock your iPhone again. Otherwise it's done while your iPhone charges." : "Saved on this iPhone.")
    }

    /// Says nothing about the recording itself, because this shows on the lock screen.
    static func recordingDone() {
        post("A recording is ready", "Open the app to read it.")
    }

    private static func post(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
