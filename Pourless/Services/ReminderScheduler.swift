import Foundation
import UserNotifications

/// Schedules the daily "log your day" reminder with local notifications only.
///
/// Reminders are scheduled one per day for the coming weeks, so a day that is
/// already logged can be skipped. The list is rebuilt whenever the app opens,
/// and when the journal or the settings change which reminders are due.
final class ReminderScheduler {
    static let shared = ReminderScheduler()

    static let categoryID = "pourless.daily"
    static let logDryAction = "pourless.action.dry"
    static let logDrinksAction = "pourless.action.log"
    static let dayKey = "day"

    private let idPrefix = "pourless.reminder."
    private let horizon = 50
    private let center = UNUserNotificationCenter.current()

    /// The reminder times that were last handed to iOS, in seconds since 1970. Stored, because
    /// a tap on the live tally can start the app in the background just to count one drink.
    private var scheduledTimes: [TimeInterval]? {
        get { UserDefaults.standard.array(forKey: "scheduledReminderTimes") as? [TimeInterval] }
        set { UserDefaults.standard.set(newValue, forKey: "scheduledReminderTimes") }
    }

    func registerCategories() {
        let dry = UNNotificationAction(
            identifier: Self.logDryAction,
            title: String(localized: "Log a dry day"),
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "drop")
        )
        let log = UNNotificationAction(
            identifier: Self.logDrinksAction,
            title: String(localized: "Log drinks…"),
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "plus.circle")
        )
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.categoryID, actions: [dry, log], intentIdentifiers: [], options: [])
        ])
    }

    func requestAuthorization(_ completion: @escaping (Bool) -> Void) {
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    func authorizationStatus(_ completion: @escaping (UNAuthorizationStatus) -> Void) {
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async { completion(status) }
        }
    }

    /// The coming reminder times, one per day, leaving out days already logged
    /// when the user asked for that. Empty while the reminder is off. The live
    /// tally pops up at these times too.
    func upcomingSlots(limit: Int? = nil) -> [(day: DayKey, date: Date)] {
        let settings = AppSettings.shared
        guard settings.reminderEnabled else { return [] }
        let minutes = settings.reminderMinutes
        let skipped: Set<DayKey> = settings.reminderSkipLogged ? Set(LogStore.shared.entries.keys) : []
        let calendar = Calendar.gregorianLocal
        let now = Date()
        let today = DayKey.today
        var slots: [(day: DayKey, date: Date)] = []
        for offset in 0..<horizon {
            let day = today.adding(days: offset)
            if skipped.contains(day) { continue }
            let components = DateComponents(year: day.year, month: day.month, day: day.day, hour: minutes / 60, minute: minutes % 60)
            guard let date = calendar.date(from: components), date > now else { continue }
            slots.append((day, date))
            if let limit, slots.count >= limit { break }
        }
        return slots
    }

    /// Brings pending reminders in line with the current settings and journal. Call on the main thread.
    ///
    /// Replacing them all keeps the part of iOS that also draws the Lock Screen and the Dynamic
    /// Island busy, so that taps on the live tally wait. It is only done when the times
    /// changed, or with `force` when the app opens, in case iOS dropped some.
    func reschedule(force: Bool = false) {
        // A reminder for a day that has since been logged is no longer useful.
        let logged = LogStore.shared.entries.keys.map { idPrefix + $0.string }
        center.removeDeliveredNotifications(withIdentifiers: logged)

        let slots = upcomingSlots()
        let times = slots.map(\.date.timeIntervalSince1970)
        let now = Date().timeIntervalSince1970
        if !force, let scheduledTimes, scheduledTimes.filter({ $0 > now }) == times { return }
        scheduledTimes = times

        center.removeAllPendingNotificationRequests()
        let calendar = Calendar.gregorianLocal
        for (day, date) in slots {
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let content = UNMutableNotificationContent()
            content.title = String(localized: "How was today?")
            content.body = Self.message(for: day)
            content.sound = .default
            content.categoryIdentifier = Self.categoryID
            content.threadIdentifier = Self.categoryID
            content.userInfo = [Self.dayKey: day.string]

            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            center.add(UNNotificationRequest(identifier: idPrefix + day.string, content: content, trigger: trigger))
        }
    }

    /// Sends a reminder in five seconds so the user can see what it looks like.
    func sendTest() {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "How was today?")
        content.body = String(localized: "This is how your reminder will look. Long-press it to log without opening the app.")
        content.sound = .default
        content.categoryIdentifier = Self.categoryID
        content.userInfo = [Self.dayKey: DayKey.today.string]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        center.add(UNNotificationRequest(identifier: "pourless.test", content: content, trigger: trigger))
    }

    private static func message(for day: DayKey) -> String {
        let messages = [
            String(localized: "Take five seconds to colour in today."),
            String(localized: "Dry or not, every entry makes your calendar more honest."),
            String(localized: "Long-press this reminder to log a dry day without opening the app."),
        ]
        return messages[((day.ordinal % messages.count) + messages.count) % messages.count]
    }
}
