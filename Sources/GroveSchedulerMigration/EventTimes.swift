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
/// midnight there. So they start at other points in time while the user is in another time zone, and it isn't stored where that was.
@available(iOS 18, macOS 15, watchOS 11, *)
final class EventTimes {
    /// How the date of an event is found.
    private enum Dates {
        /// The event has a time, so it is always at the same point in time.
        case ofTimes
        /// The event takes the whole day, on the days that the recurrence rule contains.
        case ofRule(Calendar.RecurrenceRule)
        /// The event takes the whole day. Its date doesn't depend on a time zone, or is counted from the start. So it is the day that the user saw.
        case ofUser
    }

    /// The time zone in which the task was created. A task that is due once doesn't contain it.
    let timeZone: TimeZone
    private let currentTimeZone: TimeZone
    private let dates: Dates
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
        let timeZone = recurrence?.calendar.timeZone ?? currentTimeZone
        self.recurrence = recurrence
        self.currentTimeZone = currentTimeZone
        self.timeZone = timeZone
        if !schedule.duration.isAllDay {
            self.dates = .ofTimes
            self.start = schedule.startDate
        } else if let recurrence, recurrence.calendar != .autoupdatingCurrent {
            self.dates = recurrence.containsDays ? .ofRule(recurrence) : .ofUser
            self.start = schedule.startDate
        } else {
            self.dates = .ofUser
            self.start = timeZone.start(of: Self.date(startingAt: schedule.startDate, in: [timeZone, currentTimeZone]))
        }
    }

    /// The date that the user saw when a day started where they were.
    ///
    /// - Parameters:
    ///   - midnight: When the day started.
    ///   - timeZones: The time zones in which the user probably was.
    private static func date(startingAt midnight: Date, in timeZones: [TimeZone]) -> LocalDate {
        for timeZone in timeZones {
            let date = LocalDate(midnight, in: timeZone)
            if timeZone.start(of: date) == midnight {
                return date
            }
        }
        // 13 hours after midnight, it is the same date in Greenwich for everyone who is at most 10 hours behind it or 13 hours ahead of it.
        return LocalDate(midnight.addingTimeInterval(13 * 3600), in: .gmt)
    }

    /// The local date of an event that was completed.
    ///
    /// - Parameter start: When the event started. If it takes the whole day, this is midnight where the user was.
    func date(of start: Date) -> LocalDate {
        let date: LocalDate
        switch dates {
        case .ofTimes:
            return LocalDate(start, in: timeZone)
        case let .ofRule(rule):
            date = self.date(of: rule, movedTo: start)
        case .ofUser:
            date = Self.date(startingAt: start, in: [timeZone, currentTimeZone])
        }
        // The old scheduler shows a task up to two days too early while the user is further west than at home.
        return [0, 1, 2, -1].map { date.adding(days: $0) }.first { isDue(on: $0) } ?? date
    }

    /// The local date that the recurrence rule gives for an event, before the old scheduler moves the event back to midnight where the user was.
    private func date(of rule: Calendar.RecurrenceRule, movedTo midnight: Date) -> LocalDate {
        /// The time of the events. The rule takes what it doesn't contain from the point in time from which it counts.
        func time(countingFrom start: Date) -> LocalTime {
            let time = LocalTime(start, in: timeZone)
            return LocalTime(
                hour: rule.hours.min() ?? time.hour,
                minute: rule.minutes.min() ?? time.minute,
                second: rule.seconds.min() ?? time.second
            ) ?? time
        }
        func lastMidnight(before date: Date) -> Date {
            currentTimeZone.start(of: LocalDate(date, in: currentTimeZone))
        }
        let date = LocalDate(midnight, in: timeZone)
        let nextDate = date.adding(days: 1)
        // If the user is still in the same place, the event can be calculated again. This includes the clock changes there.
        let timeHere = time(countingFrom: lastMidnight(before: start))
        if let date = [date, nextDate].first(where: { lastMidnight(before: timeZone.date(of: $0, at: timeHere)) == midnight }) {
            return date
        }
        // Otherwise, the clocks probably change there when they change at home. Then all events start at the same local time.
        return timeZone.date(of: date, at: time(countingFrom: midnight)) >= midnight ? date : nextDate
    }

    /// The local time of an event that was completed, or `nil` if it takes the whole day.
    func time(of start: Date) -> LocalTime? {
        if case .ofTimes = dates {
            LocalTime(start, in: timeZone)
        } else {
            nil
        }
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


@available(iOS 18, macOS 15, watchOS 11, *)
extension Calendar.RecurrenceRule {
    /// Whether the rule itself contains the days on which something is due. Otherwise, they are counted from the start.
    fileprivate var containsDays: Bool {
        !(weekdays.isEmpty && daysOfTheMonth.isEmpty && daysOfTheYear.isEmpty)
    }
}
#endif
