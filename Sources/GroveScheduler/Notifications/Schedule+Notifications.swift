//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import UserNotifications


@available(iOS 18, macOS 15, watchOS 11, *)
extension Schedule {
    enum NotificationMatchingHint: Codable, Sendable, Hashable {
        case none
        // swiftlint:disable:next enum_case_associated_values_count
        case components(month: Int?, day: Int?, hour: Int?, minute: Int, second: Int, weekday: Int?)
        case allDayNotification(weekday: Int?)
        
        func dateComponents(
            calendar: Calendar,
            preferredNotificationTime: NotificationTime?,
            allDayNotificationTime: NotificationTime
        ) -> DateComponents? {
            switch self {
            case .none:
                return nil
            case let .components(month, day, hour, minute, second, weekday):
                let time = preferredNotificationTime
                return DateComponents(
                    calendar: calendar,
                    month: month,
                    day: day,
                    hour: time?.hour ?? hour,
                    minute: time?.minute ?? minute,
                    second: time?.second ?? second,
                    weekday: weekday
                )
            case let .allDayNotification(weekday):
                let time = allDayNotificationTime
                return DateComponents(
                    calendar: calendar,
                    hour: time.hour,
                    minute: time.minute,
                    second: time.second,
                    weekday: weekday
                )
            }
        }
    }
    
    
    static func notificationTime(for start: Date, duration: Duration, allDayNotificationTime: NotificationTime) -> Date {
        if duration.isAllDay {
            let time = allDayNotificationTime
            guard let morning = Calendar.current.date(bySettingHour: time.hour, minute: time.minute, second: time.second, of: start) else {
                preconditionFailure("Failed to set hour of start date \(start)")
            }
            return morning
        } else {
            return start
        }
    }
    
    
    static func notificationMatchingHint(
        forMatchingInterval interval: Int,
        month: Int? = nil,
        day: Int? = nil,
        hour: Int?,
        minute: Int,
        second: Int,
        weekday: Int? = nil,
        consider duration: Duration
    ) -> NotificationMatchingHint {
        guard interval == 1 else {
            return .none
        }
        if duration.isAllDay {
            return .allDayNotification(weekday: weekday)
        } else {
            return .components(month: month, day: day, hour: hour, minute: minute, second: second, weekday: weekday)
        }
    }

    func canBeScheduledAsRepeatingCalendarTrigger(
        preferredNotificationTime: NotificationTime?,
        allDayNotificationTime: NotificationTime,
        now: Date
    ) -> Bool {
        guard notificationMatchingHint != .none, let recurrence else {
            return false // needs to be repetitive and have a interval hint
        }

        if case .allDayNotification(weekday: nil) = notificationMatchingHint, [.monthly, .yearly].contains(recurrence.frequency) {
            return false // the hint has no day or month, so the trigger would fire every day
        }

        if now > start {
            return true // if we are past the start date, it is definitely possible
        }

        // otherwise, check if it still works (e.g., we have Monday, start date is Wednesday and schedule reoccurs every Friday).
        guard let components = notificationMatchingHint.dateComponents(
            calendar: recurrence.calendar,
            preferredNotificationTime: preferredNotificationTime,
            allDayNotificationTime: allDayNotificationTime
        ) else {
            return false
        }
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        guard let nextDate = trigger.nextTriggerDate() else {
            return false
        }

        let nextOccurrences = nextOccurrences(in: now..., count: 2)
        guard let nextOccurrence = nextOccurrences.first,
              nextOccurrences.count >= 2 else {
            // we require at least two next occurrences to justify a **repeating** calendar-based trigger
            return false
        }
        
        /// The time the next occurrence's notification should be sent out.
        let nextOccurrenceEffectiveNotificationTime: Date = if duration.isAllDay {
            // we deliver notifications for all day occurrences at a different time
            allDayNotificationTime.date(in: nextOccurrence.start, using: recurrence.calendar)
        } else if let preferredNotificationTime {
            preferredNotificationTime.date(in: nextOccurrence.start, using: recurrence.calendar)
        } else {
            nextOccurrence.start
        }
        return nextDate == nextOccurrenceEffectiveNotificationTime
    }
}
#endif
