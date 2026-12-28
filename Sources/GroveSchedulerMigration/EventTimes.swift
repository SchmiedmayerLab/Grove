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
///
/// Events that take the whole day need more work. The old scheduler counts them from midnight where the user is, and moves each of them back to the last
/// midnight there. While the user is in another time zone, they start at other points in time than at home.
@available(iOS 18, macOS 15, watchOS 11, *)
final class EventTimes {
    /// What is needed to find the date of an event that takes the whole day.
    private enum WholeDays {
        /// It isn't known in which time zone the task was created, so the nearest midnight is the best guess.
        case unknownTimeZone
        /// The recurrence rule takes the time and the day from the start, unless it contains them.
        case rule(containsHour: Bool, containsDay: Bool)
    }

    /// The time zone in which the task was created. A task that is due once doesn't contain it.
    let timeZone: TimeZone
    private let currentTimeZone: TimeZone
    /// `nil` for an event that has a time.
    private let wholeDays: WholeDays?
    /// The start of the first event, or of the time from which the events are counted.
    private let start: Date
    private let recurrence: Calendar.RecurrenceRule?
    /// The dates of all events until a point in time. They are only calculated if they are needed.
    private var knownDates: (dates: Set<LocalDate>, end: Date) = ([], .distantPast)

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
        let recurrence = schedule.recurrence
        self.recurrence = recurrence
        self.currentTimeZone = currentTimeZone
        self.timeZone = recurrence?.calendar.timeZone ?? currentTimeZone
        guard schedule.duration.isAllDay else {
            self.wholeDays = nil
            self.start = schedule.startDate
            return
        }
        guard let recurrence, recurrence.calendar != .autoupdatingCurrent else {
            self.wholeDays = .unknownTimeZone
            self.start = timeZone.start(of: Self.date(ofNearestMidnight: schedule.startDate, in: timeZone))
            return
        }
        self.start = schedule.startDate
        self.wholeDays = .rule(
            containsHour: !recurrence.hours.isEmpty,
            containsDay: !(recurrence.weekdays.isEmpty && recurrence.daysOfTheMonth.isEmpty && recurrence.daysOfTheYear.isEmpty)
        )
    }

    private static func date(ofNearestMidnight midnight: Date, in timeZone: TimeZone) -> LocalDate {
        let date = LocalDate(midnight, in: timeZone)
        let nextDate = date.adding(days: 1)
        let isNearer = midnight.timeIntervalSince(timeZone.start(of: date)) <= timeZone.start(of: nextDate).timeIntervalSince(midnight)
        return isNearer ? date : nextDate
    }

    /// The local date of an event that was completed.
    ///
    /// - Parameter start: When the event started. If it takes the whole day, this is midnight where the user was.
    func date(of start: Date) -> LocalDate {
        let date: LocalDate
        switch wholeDays {
        case nil:
            return LocalDate(start, in: timeZone)
        case .unknownTimeZone:
            date = Self.date(ofNearestMidnight: start, in: timeZone)
        case let .rule(containsHour, containsDay):
            let event = event(movedTo: start)
            // If the time and the day come from the start, it has moved back with the events, so they are late by less than a day.
            let isLate = !containsHour && !containsDay && event.time > time(from: self.start)
            date = isLate ? event.date.adding(days: 1) : event.date
        }
        // The start can also have moved to the day before, and a clock change can move an event by a day.
        return [0, 1, -1].map { date.adding(days: $0) }.first { isDue(on: $0) } ?? date
    }

    /// The local date and time that the recurrence rule gives for an event, before the old scheduler moves it back to midnight where the user was.
    private func event(movedTo midnight: Date) -> (date: LocalDate, time: LocalTime) {
        let date = LocalDate(midnight, in: timeZone)
        // It isn't stored where the user was. They probably were at home, or are still in the same place. Both include the clock changes there.
        // If this was somewhere else, midnight was at the same time every day.
        let places: [(Date) -> Date] = [timeZone, currentTimeZone].map { place in { place.start(of: LocalDate($0, in: place)) } }
            + [{ midnight.addingTimeInterval(($0.timeIntervalSince(midnight) / 86_400).rounded(.down) * 86_400) }]
        for lastMidnight in places {
            let time = time(from: lastMidnight(start))
            if let date = [date, date.adding(days: 1)].first(where: { lastMidnight(timeZone.date(of: $0, at: time)) == midnight }) {
                return (date, time)
            }
        }
        return (date, LocalTime(midnight, in: timeZone))
    }

    /// The time of the events if the schedule starts at a point in time.
    private func time(from start: Date) -> LocalTime {
        let time = LocalTime(start, in: timeZone)
        return LocalTime(
            hour: recurrence?.hours.min() ?? time.hour,
            minute: recurrence?.minutes.min() ?? time.minute,
            second: recurrence?.seconds.min() ?? time.second
        ) ?? time
    }

    /// The local time of an event that was completed, or `nil` if it takes the whole day.
    func time(of start: Date) -> LocalTime? {
        wholeDays == nil ? LocalTime(start, in: timeZone) : nil
    }

    private func isDue(on date: LocalDate) -> Bool {
        let end = timeZone.start(of: date.adding(days: 1))
        if knownDates.end < end {
            // Most of the next questions are about later dates, so this calculates another year.
            let laterEnd = end.addingTimeInterval(366 * 86_400)
            knownDates = (Set(dates(in: .distantPast..<laterEnd)), laterEnd)
        }
        return knownDates.dates.contains(date)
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
