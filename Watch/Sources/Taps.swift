import os
import UserNotifications
import WatchKit

/// Taps the wrist. With the screen on, left and right feel different. With the wrist down, the system allows an app only
/// notifications, and they all have the same tap.
@MainActor
final class Taps: NSObject, UNUserNotificationCenterDelegate {
    private static let category = "prompt"
    private nonisolated static let log = Logger(subsystem: "com.j23n.wayfinder.watch", category: "taps")

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [UNNotificationAction(identifier: "open", title: "Open", options: .foreground)], intentIdentifiers: [])])
    }

    /// Whether the system hasn't asked the person yet.
    func canAsk() async -> Bool { await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined }

    func ask() async { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }

    func play(_ haptic: WKHapticType) { WKInterfaceDevice.current().play(haptic) }

    /// Each notification takes the place of the last one. It needs an ID of its own: with the same one, the watch changes the
    /// old notification without a tap.
    func notify(_ prompt: Wrist.Prompt) {
        clear()
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (prompt.title, prompt.text)
        content.sound = .default
        content.categoryIdentifier = Self.category
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
            if let error { Self.log.error("No notification: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func clear() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }

    /// The app is still in front when the wrist goes down, and then a notification shows only when it says so.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
}
