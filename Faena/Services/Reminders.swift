import Foundation
import UserNotifications

/// Local notifications for tasks with ⏰. Rescheduled after each reload: the next 60 (iOS allows 64 pending per app).
enum Reminders {
    private static let prefix = "faena."

    static func reschedule(_ tasks: [TaskItem]) async {
        #if DEBUG
        // With a test server (screenshots in the simulator) notification permission isn't requested: the prompt covers
        // the screen.
        if ProcessInfo.processInfo.environment["FAENA_SERVER"] != nil { return }
        #endif
        let center = UNUserNotificationCenter.current()
        let now = Date()
        let upcoming = tasks
            .filter(\.isOpen)
            .compactMap { t in t.reminder.flatMap(Day.dateTime).map { (t, $0) } }
            .filter { $0.1 > now }
            .sorted { $0.1 < $1.1 }
            .prefix(60)
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        guard !upcoming.isEmpty else { return }
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
        for (t, date) in upcoming {
            let content = UNMutableNotificationContent()
            content.title = t.title
            content.body = t.note
            content.sound = .default
            content.userInfo = ["path": t.path]
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let request = UNNotificationRequest(identifier: prefix + t.id, content: content,
                                                trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            try? await center.add(request)
        }
    }
}
