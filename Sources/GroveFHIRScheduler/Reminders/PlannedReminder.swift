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

    /// The reminders that a device should schedule after a point in time, the most important ones first.
    ///
    /// A device can only schedule a few reminders in advance. The next one of every task comes first, so that a daily task doesn't leave out the reminder
    /// for a survey that is due in three weeks. All others follow in the order of their dates.
    ///
    /// This implements "Reminders" in `docs/fhir-scheduler/behavior.md`.
    ///
    /// - Parameters:
    ///   - count: How many reminders the device can schedule.
    ///   - state: The tasks and completions of the user.
    ///   - now: The current point in time.
    ///   - timeZone: The time zone in which the user is.
    ///   - wholeDayTime: When the user is reminded of an occurrence that takes the whole day.
    ///   - isIncluded: Whether the app wants a reminder for an occurrence.
    @MainActor
    static func next(
        _ count: Int,
        in state: SchedulerState,
        after now: Date,
        in timeZone: TimeZone,
        wholeDayTime: LocalTime,
        where isIncluded: (TaskOccurrence) async -> Bool = { _ in true }
    ) async -> [PlannedReminder] {
        var reminders: [PlannedReminder] = []
        for days in horizons {
            var included: [PlannedReminder] = []
            let candidates = await all(in: state, after: now, in: timeZone, wholeDayTime: wholeDayTime, days: days)
            for reminder in candidates where await isIncluded(reminder.occurrence) {
                included.append(reminder)
            }
            reminders = prioritized(included)
            if reminders.count >= count {
                break
            }
        }
        return Array(reminders.prefix(count))
    }

    /// The reminders for all open occurrences in the next days, in the order of their dates.
    @concurrent
    private static func all(
        in state: SchedulerState,
        after now: Date,
        in timeZone: TimeZone,
        wholeDayTime: LocalTime,
        days: Int
    ) async -> [PlannedReminder] {
        // In a few time zones, the clocks change at midnight. A time late on the day before can then be today.
        let yesterday = LocalDate(now, in: timeZone).adding(days: -1)
        // The occurrences are already in the order of their dates and times, which Swift's sorting keeps for equal dates.
        return state.occurrences(in: yesterday...yesterday.adding(days: days + 1))
            .compactMap { PlannedReminder(of: $0, after: now, in: timeZone, wholeDayTime: wholeDayTime) }
            .sorted { $0.date < $1.date }
    }

    /// Moves the next reminder of every task to the front.
    private static func prioritized(_ reminders: [PlannedReminder]) -> [PlannedReminder] {
        var latest: [TaskIdentifier: Date] = [:]
        var next: [PlannedReminder] = []
        var others: [PlannedReminder] = []
        for reminder in reminders {
            switch latest.updateValue(reminder.date, forKey: reminder.occurrence.id.task) {
            case nil:
                next.append(reminder)
            case reminder.date:
                // A task with several times a day can have a single time for its reminder. One reminder is enough then.
                continue
            default:
                others.append(reminder)
            }
        }
        return next + others
    }
}
