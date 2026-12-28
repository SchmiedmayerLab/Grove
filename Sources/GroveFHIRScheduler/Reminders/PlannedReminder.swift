//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// A reminder that a device should deliver.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PlannedReminder: Hashable, Sendable {
    /// The occurrence that the user is reminded of.
    let occurrence: TaskOccurrence
    /// The point in time at which the device delivers the reminder.
    let date: Date
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension PlannedReminder {
    /// How many days the scheduler looks ahead. It only looks further if there are few reminders.
    private static let horizons = [28, 366]

    /// Creates the reminder for an occurrence, or returns `nil` if the user shouldn't be reminded of it.
    private init?(of occurrence: TaskOccurrence, after now: Date, in timeZone: TimeZone, wholeDayTime: LocalTime) {
        guard occurrence.state == .open, let reminder = occurrence.version?.reminder else {
            return nil
        }
        let time = switch reminder {
        case .atStart: occurrence.time ?? wholeDayTime
        case .at(let time): time
        }
        let date = timeZone.date(of: occurrence.date, at: time)
        guard date > now else {
            return nil
        }
        self.init(occurrence: occurrence, date: date)
    }

    /// The reminders that are due after a point in time, the most important ones first.
    ///
    /// A device can only schedule a few reminders in advance. The next one of every task comes first, so that a daily task doesn't leave out the reminder
    /// for a survey that is due in three weeks. All others follow in the order of their dates.
    ///
    /// This implements "Reminders" in `docs/fhir-scheduler/behavior.md`.
    ///
    /// - Parameters:
    ///   - state: The tasks and completions of the user.
    ///   - now: The current point in time.
    ///   - timeZone: The time zone in which the user is.
    ///   - wholeDayTime: When the user is reminded of an occurrence that takes the whole day.
    ///   - count: How many reminders are needed. There can be more in the result.
    @concurrent
    static func all(
        in state: SchedulerState,
        after now: Date,
        in timeZone: TimeZone,
        wholeDayTime: LocalTime,
        count: Int
    ) async -> [PlannedReminder] {
        let today = LocalDate(now, in: timeZone)
        var reminders: [PlannedReminder] = []
        for days in horizons {
            reminders = state.occurrences(in: today...today.adding(days: days)).compactMap { occurrence in
                PlannedReminder(of: occurrence, after: now, in: timeZone, wholeDayTime: wholeDayTime)
            }
            if reminders.count >= count {
                break
            }
        }
        var tasks: Set<TaskIdentifier> = []
        var latest: [TaskIdentifier: Date] = [:]
        var next: [PlannedReminder] = []
        var others: [PlannedReminder] = []
        // The occurrences are already in the order of their dates and times, which Swift's sorting keeps for equal dates.
        for reminder in reminders.sorted(by: { $0.date < $1.date }) {
            let task = reminder.occurrence.id.task
            // A task with several times a day can have a single time for its reminder. One reminder is enough then.
            guard latest.updateValue(reminder.date, forKey: task) != reminder.date else {
                continue
            }
            if tasks.insert(task).inserted {
                next.append(reminder)
            } else {
                others.append(reminder)
            }
        }
        return next + others
    }
}
