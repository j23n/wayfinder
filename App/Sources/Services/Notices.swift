import os
import UIKit
import UserNotifications
import WayfinderKit

/// Prompts on a trip by public transport, for when nobody looks at the app: where to get on and off, and when the person is off
/// the way. A watch that the iPhone is paired with shows them too while the iPhone is locked.
@MainActor
final class Notices {
    private nonisolated static let log = Logger(subsystem: "com.j23n.wayfinder", category: "notices")
    /// Tests and the tour have no notifications.
    private let isLive: Bool
    private var planned: [Date] = []

    init(isLive: Bool) { self.isLive = isLive }

    /// The system asks the person once, when they start their first trip by public transport.
    func ask() {
        guard isLive else { return }
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    /// Whether the person wants them.
    var isAllowed: Bool {
        get async {
            guard isLive else { return false }
            return await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
        }
    }

    /// Shows a prompt. With the app on screen, which has it already, the iPhone only vibrates.
    /// - Parameter isQuiet: when the voice says it too.
    func show(_ prompt: Guide.Prompt, isQuiet: Bool) {
        guard isLive else { return }
        if UIApplication.shared.applicationState == .active { UINotificationFeedbackGenerator().notificationOccurred(.warning) } else {
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            add(prompt, hasSound: !isQuiet)
        }
    }

    /// Without a position, as in a tunnel, the system may stop the app. So it gets the prompts to get off ahead, and shows each
    /// 15 seconds after its time, unless the app has shown it by then.
    func plan(_ prompts: [(prompt: Guide.Prompt, time: Date)]) {
        guard isLive, prompts.count != planned.count || zip(prompts, planned).contains(where: { abs($0.time.timeIntervalSince($1)) > 15 }) else { return }
        planned = prompts.map(\.time)
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        for (prompt, time) in prompts {
            add(prompt, hasSound: true, trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, time.timeIntervalSinceNow + 15), repeats: false))
        }
    }

    func clear() {
        plan([])
        if isLive { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
    }

    private func add(_ prompt: Guide.Prompt, hasSound: Bool, trigger: UNNotificationTrigger? = nil) {
        let content = UNMutableNotificationContent()
        (content.title, content.body) = (prompt.title, prompt.text)
        if hasSound { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)) { error in
            if let error { Self.log.error("No notification: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
