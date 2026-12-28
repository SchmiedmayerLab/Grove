//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
public import UserNotifications


/// The names that notifications of the scheduler use.
@available(iOS 18, macOS 15, watchOS 11, *)
enum ReminderFormat {
    /// All of them begin with this. The other scheduler removes everything that begins with `<bundle id>.scheduler.notification`.
    static let prefix = "\(Bundle.main.bundleIdentifier ?? "app").tasks.reminder"
    static let occurrenceKey = "\(prefix).occurrence"

    static func isReminder(_ id: String) -> Bool {
        id.hasPrefix(prefix + ".")
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension UNNotificationRequest {
    /// Creates the notification for a reminder.
    ///
    /// - Parameters:
    ///   - reminder: The reminder.
    ///   - timeZone: The time zone in which the user is.
    ///   - prepare: Changes the content.
    @MainActor
    convenience init(_ reminder: PlannedReminder, in timeZone: TimeZone, prepare: (UNMutableNotificationContent) -> Void) {
        let occurrence = reminder.occurrence
        let content = UNMutableNotificationContent()
        content.title = occurrence.title.localized()
        content.body = occurrence.instructions?.localized() ?? ""
        content.sound = .default
        content.threadIdentifier = "\(ReminderFormat.prefix).\(occurrence.id.task)"
        if let category = occurrence.version?.category {
            content.categoryIdentifier = TaskReminders.notificationCategory(for: category)
        }
        prepare(content)
        content.userInfo[ReminderFormat.occurrenceKey] = occurrence.id.userInfo
        // Without a time zone, the reminder stays at its local time if the user travels.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reminder.date)
        if Calendar.current.identifier != .gregorian {
            // The system would take the year for one of the user's calendar.
            components.calendar = calendar
        }
        self.init(
            identifier: "\(ReminderFormat.prefix).\(occurrence.id.task).\(occurrence.date)\(occurrence.time.map { "T\($0)" } ?? "")",
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskOccurrence.ID {
    /// The identity as the values that a notification can contain.
    fileprivate var userInfo: [String: String] {
        var userInfo = ["system": task.system, "value": task.value, "date": date.description]
        userInfo["time"] = time?.description
        return userInfo
    }

    /// Reads the occurrence that a reminder belongs to, for example to open its task when the user taps the reminder.
    ///
    /// The scheduler can still be connecting when the app was opened by a tap. Wait until ``FHIRScheduler/isConnected`` is `true` before you look up the
    /// occurrence with ``FHIRScheduler/occurrence(_:)``.
    ///
    /// - Parameter content: The content of the notification.
    /// - Returns: `nil` if the notification isn't a reminder of the scheduler.
    public init?(reminder content: UNNotificationContent) {
        guard let userInfo = content.userInfo[ReminderFormat.occurrenceKey] as? [String: String],
              let system = userInfo["system"], let value = userInfo["value"], let date = userInfo["date"].flatMap({ LocalDate($0) }) else {
            return nil
        }
        let time = userInfo["time"].flatMap { LocalTime($0) }
        guard userInfo["time"] == nil || time != nil else {
            return nil
        }
        self.init(task: TaskIdentifier(system: system, value: value), date: date, time: time)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension UNNotificationRequest {
    /// Whether another request shows the same reminder at the same time. Adding it again could make the system miss a reminder that is due right now.
    func isEquivalent(to other: UNNotificationRequest) -> Bool {
        (trigger as? UNCalendarNotificationTrigger)?.dateComponents == (other.trigger as? UNCalendarNotificationTrigger)?.dateComponents
            && content.title == other.content.title
            && content.subtitle == other.content.subtitle
            && content.body == other.content.body
            && content.sound == other.content.sound
            && content.badge == other.content.badge
            && content.interruptionLevel == other.content.interruptionLevel
            && content.categoryIdentifier == other.content.categoryIdentifier
            && content.threadIdentifier == other.content.threadIdentifier
    }
}
#endif
