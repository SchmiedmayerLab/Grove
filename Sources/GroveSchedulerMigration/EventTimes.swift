//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import GroveFHIRScheduler
import GroveScheduler


/// The local dates and times of the events of a schedule in the old scheduler, in the time zone in which its task was created.
@available(iOS 18, macOS 15, watchOS 11, *)
struct EventTimes {
    /// The time zone in which the task was created. A task that is due once doesn't contain it.
    let timeZone: TimeZone
    /// Whether the schedule names the time zone in which the task was created. Otherwise, ``timeZone`` is the current one.
    private let hasTimeZone: Bool
    private let isAllDay: Bool
    /// The start of the first event, or of the time from which the events are counted.
    private let start: Date
    private let recurrence: Calendar.RecurrenceRule?

    /// The local date of the first event, or `nil` if the schedule has none.
    var firstDate: LocalDate? {
        let first = if let recurrence {
            recurrence.recurrences(of: start).first { _ in true }
        } else {
            Optional(start)
        }
        return first.map { LocalDate($0, in: timeZone) }
    }

    init(_ schedule: Schedule) {
        recurrence = schedule.recurrence
        timeZone = recurrence?.calendar.timeZone ?? .current
        hasTimeZone = recurrence.map { $0.calendar != .autoupdatingCurrent } ?? false
        isAllDay = schedule.duration.isAllDay
        if isAllDay {
            // `Schedule` calculates its events from midnight in the current time zone. If the user has travelled since, they are on other dates.
            start = timeZone.start(of: Self.date(ofMidnight: schedule.startDate, in: timeZone, isKnown: hasTimeZone))
        } else {
            start = schedule.startDate
        }
    }

    /// The date of an event that takes the whole day.
    ///
    /// It starts at midnight where the user was. The old scheduler moves an event back to the last midnight there, never forward. The event is therefore on
    /// the date whose midnight in the time zone of its task comes next. If that time zone is unknown, it is the date of the nearest midnight.
    private static func date(ofMidnight midnight: Date, in timeZone: TimeZone, isKnown isTimeZoneKnown: Bool) -> LocalDate {
        guard isTimeZoneKnown else {
            return LocalDate(midnight.addingTimeInterval(12 * 60 * 60), in: timeZone)
        }
        let date = LocalDate(midnight, in: timeZone)
        return timeZone.start(of: date) == midnight ? date : date.adding(days: 1)
    }

    /// The local date of an event that was completed.
    func date(of start: Date) -> LocalDate {
        isAllDay ? Self.date(ofMidnight: start, in: timeZone, isKnown: hasTimeZone) : LocalDate(start, in: timeZone)
    }

    /// The local time of an event that was completed, or `nil` if it takes the whole day.
    func time(of start: Date) -> LocalTime? {
        isAllDay ? nil : LocalTime(start, in: timeZone)
    }

    /// The local dates of all events that start in a range. A date appears once for every event.
    func dates(in range: Range<Date>) -> [LocalDate] {
        guard start < range.upperBound else {
            return []
        }
        guard let recurrence else {
            return range.contains(start) ? [LocalDate(start, in: timeZone)] : []
        }
        // A schedule that ends after a number of events counts them from the beginning of the range, so the range has to begin with the first one.
        return recurrence.recurrences(of: start, in: start..<range.upperBound).lazy
            .filter { $0 >= range.lowerBound }
            .map { LocalDate($0, in: timeZone) }
    }
}
#endif
