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
/// Events that take the whole day need more work. The old scheduler calculates them from midnight where the user is, and moves each of them back to the last
/// midnight there. While the user is in another time zone, they start at other points in time than at home.
@available(iOS 18, macOS 15, watchOS 11, *)
final class EventTimes {
    /// How to find the date of an event that takes the whole day, from the midnight at which it started where the user was.
    private enum WholeDays {
        /// The event is on the date on which this time comes next, because it was moved back to midnight.
        case next(LocalTime)
        /// The event is on the date that it was at that moment. Its recurrence rule names the day, but the old scheduler took the time from midnight.
        case sameDate
        /// It isn't known in which time zone the task was created, so this is the best guess.
        case nearestMidnight
    }

    /// The time zone in which the task was created. A task that is due once doesn't contain it.
    let timeZone: TimeZone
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
        self.timeZone = recurrence?.calendar.timeZone ?? currentTimeZone
        guard schedule.duration.isAllDay else {
            self.wholeDays = nil
            self.start = schedule.startDate
            return
        }
        guard let recurrence, recurrence.calendar != .autoupdatingCurrent else {
            self.wholeDays = .nearestMidnight
            self.start = timeZone.start(of: Self.date(ofNearestMidnight: schedule.startDate, in: timeZone))
            return
        }
        self.start = schedule.startDate
        // The rule takes everything that it doesn't contain from the start.
        let startTime = LocalTime(schedule.startDate, in: timeZone)
        if let hour = recurrence.hours.min() {
            let minute = recurrence.minutes.min() ?? startTime.minute
            let second = recurrence.seconds.min() ?? startTime.second
            self.wholeDays = .next(LocalTime(hour: hour, minute: minute, second: second) ?? startTime)
        } else if recurrence.weekdays.isEmpty, recurrence.daysOfTheMonth.isEmpty, recurrence.daysOfTheYear.isEmpty {
            self.wholeDays = .next(startTime)
        } else {
            self.wholeDays = .sameDate
        }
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
        let today = LocalDate(start, in: timeZone)
        guard let wholeDays else {
            return today
        }
        let date = switch wholeDays {
        case .next(let time): timeZone.date(of: today, at: time) >= start ? today : today.adding(days: 1)
        case .sameDate: today
        case .nearestMidnight: Self.date(ofNearestMidnight: start, in: timeZone)
        }
        // If the rule takes the day from the start, it can be the day before in another time zone, and a clock change can move it by a day too.
        return [0, 1, -1].map { date.adding(days: $0) }.first { isDue(on: $0) } ?? date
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
