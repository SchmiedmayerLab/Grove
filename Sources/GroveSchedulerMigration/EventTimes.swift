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
final class EventTimes {
    /// The time zone in which the task was created. A task that is due once doesn't contain it.
    let timeZone: TimeZone
    /// Whether the task was created in ``timeZone``. This is only known for tasks that take the whole day, because they start at midnight.
    private let isTimeZoneKnown: Bool
    /// The time at which the events really start, or `nil` for an event that has a time in the new scheduler too.
    ///
    /// The old scheduler moves an event that takes the whole day back to midnight, but its recurrence rule can contain another time.
    private let hiddenTime: LocalTime?
    /// The start of the first event, or of the time from which the events are counted.
    private let start: Date
    private let recurrence: Calendar.RecurrenceRule?
    /// The dates on which an event that takes the whole day is due, until two years from now.
    private lazy var wholeDays = Set(dates(in: .distantPast..<Date.now.addingTimeInterval(2 * 366 * 86_400)))

    /// The local date of the first event, or `nil` if the schedule has none.
    var firstDate: LocalDate? {
        let first = if let recurrence {
            recurrence.recurrences(of: start).first { _ in true }
        } else {
            Optional(start)
        }
        return first.map { LocalDate($0, in: timeZone) }
    }

    /// - Parameters:
    ///   - schedule: The schedule.
    ///   - currentTimeZone: The time zone in which the device is.
    init(_ schedule: Schedule, currentTimeZone: TimeZone = .current) {
        recurrence = schedule.recurrence
        timeZone = recurrence?.calendar.timeZone ?? currentTimeZone
        isTimeZoneKnown = recurrence.map { $0.calendar != .autoupdatingCurrent } ?? false
            && timeZone.start(of: LocalDate(schedule.startDate, in: timeZone)) == schedule.startDate
        guard schedule.duration.isAllDay else {
            hiddenTime = nil
            start = schedule.startDate
            return
        }
        let time = LocalTime(
            hour: recurrence?.hours.min() ?? 0,
            minute: recurrence?.minutes.min() ?? 0,
            second: recurrence?.seconds.min() ?? 0
        ) ?? .midnight
        hiddenTime = time
        // `Schedule` calculates its events from midnight in the current time zone. If the user has travelled since, they are on other dates.
        start = timeZone.start(of: Self.date(ofMidnight: schedule.startDate, before: time, in: timeZone, isKnown: isTimeZoneKnown))
    }

    /// The date of an event that takes the whole day.
    ///
    /// The old scheduler moves the event back to the last midnight where the user is, never forward. It is therefore on the date on which its time comes next in
    /// the time zone of its task. If that time zone is unknown, it is the date of the nearest midnight.
    private static func date(ofMidnight midnight: Date, before time: LocalTime, in timeZone: TimeZone, isKnown isTimeZoneKnown: Bool) -> LocalDate {
        let date = LocalDate(midnight, in: timeZone)
        let nextDate = date.adding(days: 1)
        return if isTimeZoneKnown {
            timeZone.date(of: date, at: time) >= midnight ? date : nextDate
        } else {
            midnight.timeIntervalSince(timeZone.start(of: date)) <= timeZone.start(of: nextDate).timeIntervalSince(midnight) ? date : nextDate
        }
    }

    /// The local date of an event that was completed.
    func date(of start: Date) -> LocalDate {
        guard let hiddenTime else {
            return LocalDate(start, in: timeZone)
        }
        let date = Self.date(ofMidnight: start, before: hiddenTime, in: timeZone, isKnown: isTimeZoneKnown)
        // In another time zone, the old scheduler can count from another day, and show the event a day early or late.
        return [0, 1, -1].map { date.adding(days: $0) }.first(where: wholeDays.contains) ?? date
    }

    /// The local time of an event that was completed, or `nil` if it takes the whole day.
    func time(of start: Date) -> LocalTime? {
        hiddenTime == nil ? LocalTime(start, in: timeZone) : nil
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
