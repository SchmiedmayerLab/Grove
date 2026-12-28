//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation


/// When a task is due.
///
/// ```swift
/// TaskSchedule.daily(at: "08:00", "20:00")
/// TaskSchedule.weekly(every: 2, on: .monday, at: "09:00")
/// TaskSchedule.monthly(onDay: 15, ending: .on("2027-12-31"))
/// TaskSchedule.once(on: "2027-01-04", at: "14:00", lasting: .seconds(1800))
/// ```
///
/// A schedule contains local dates and times. A task that is due at 9:00 is due at 9:00 wherever the user is.
///
/// ## Topics
///
/// ### Creating a schedule
/// - ``once(on:at:lasting:)``
/// - ``once(at:lasting:starting:)``
/// - ``daily(every:at:lasting:starting:ending:)``
/// - ``weekly(every:on:at:lasting:starting:ending:)``
/// - ``monthly(every:onDay:at:lasting:starting:ending:)``
/// - ``yearly(every:at:lasting:starting:ending:)``
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskSchedule: Hashable, Sendable {
    /// On which days a task is due, counted from the schedule's start date.
    public enum Rhythm: Hashable, Sendable {
        /// Once, on the start date.
        case once
        /// Every number of days.
        case daily(every: Int)
        /// Every number of weeks, on certain days of the week. Without any, it is the weekday of the start date.
        ///
        /// Weeks start on Monday, on every device and in every region.
        case weekly(every: Int, weekdays: Set<Locale.Weekday>)
        /// Every number of months, on a certain day of the month. Without one, it is the day of the start date.
        ///
        /// In a month without that day, the task is due on the last day of the month.
        case monthly(every: Int, day: Int?)
        /// Every number of years, on the day and the month of the start date.
        case yearly(every: Int)
    }

    /// The date from which a schedule counts, for example for "every 2 weeks".
    public enum Start: Hashable, Sendable {
        /// The day on which the task is registered for the first time. Later changes to the task keep it.
        case whenRegistered
        /// A certain date. If the app passes another date later, the task moves.
        case on(LocalDate) // swiftlint:disable:this identifier_name
        /// A date that is only used if the task isn't stored yet. Afterwards, the stored date stays.
        ///
        /// This is for tasks that a device already had before it started to use this scheduler.
        case initially(LocalDate)
    }

    /// When a schedule ends.
    public enum End: Hashable, Sendable {
        /// It doesn't end.
        case never
        /// After a certain date, which is the last one on which the task can be due.
        case on(LocalDate) // swiftlint:disable:this identifier_name
        /// After a number of occurrences, counted from the start date. Missed ones count too.
        ///
        /// If the task is due several times a day, the number has to be a multiple of that.
        case after(occurrences: Int)
    }

    /// On which days the task is due.
    public var rhythm: Rhythm
    /// The times on each of these days, in ascending order. If there are none, the task takes the whole day.
    public var times: [LocalTime] {
        didSet {
            times.sort()
        }
    }
    /// How long an occurrence lasts. Without a duration, it lasts until the end of its day.
    public var duration: Duration?
    /// The date from which the schedule counts.
    public var start: Start
    /// When the schedule ends.
    public var end: End

    /// Creates a schedule.
    public init(rhythm: Rhythm, times: [LocalTime] = [], duration: Duration? = nil, start: Start = .whenRegistered, end: End = .never) {
        self.rhythm = rhythm
        self.times = times.sorted()
        self.duration = duration
        self.start = start
        self.end = end
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskSchedule {
    /// A task that is due once, on a certain date.
    ///
    /// - Parameters:
    ///   - date: The date.
    ///   - time: The time. Without one, the task takes the whole day.
    ///   - duration: How long the task takes. Without a duration, it lasts until the end of the day.
    public static func once(on date: LocalDate, at time: LocalTime? = nil, lasting duration: Duration? = nil) -> TaskSchedule {
        once(at: time, lasting: duration, starting: .on(date))
    }

    /// A task that is due once, by default on the day on which it is registered for the first time.
    ///
    /// - Parameters:
    ///   - time: The time. Without one, the task takes the whole day.
    ///   - duration: How long the task takes. Without a duration, it lasts until the end of the day.
    ///   - start: The date.
    public static func once(at time: LocalTime? = nil, lasting duration: Duration? = nil, starting start: Start = .whenRegistered) -> TaskSchedule {
        TaskSchedule(rhythm: .once, times: time.map { [$0] } ?? [], duration: duration, start: start)
    }

    /// A task that is due every day, or every few days.
    ///
    /// - Parameters:
    ///   - days: The number of days from one due day to the next.
    ///   - times: The times on each due day. Without any, the task takes the whole day.
    ///   - duration: How long an occurrence lasts. Without a duration, it lasts until the end of its day.
    ///   - start: The date from which the schedule counts.
    ///   - end: When the schedule ends.
    public static func daily(
        every days: Int = 1,
        at times: LocalTime...,
        lasting duration: Duration? = nil,
        starting start: Start = .whenRegistered,
        ending end: End = .never
    ) -> TaskSchedule {
        TaskSchedule(rhythm: .daily(every: days), times: times, duration: duration, start: start, end: end)
    }

    /// A task that is due every week, or every few weeks.
    ///
    /// - Parameters:
    ///   - weeks: The number of weeks from one due week to the next. Weeks start on Monday.
    ///   - weekdays: The days of the week. Without any, it is the weekday of the start date.
    ///   - times: The times on each due day. Without any, the task takes the whole day.
    ///   - duration: How long an occurrence lasts. Without a duration, it lasts until the end of its day.
    ///   - start: The date from which the schedule counts. The week that contains it is the first due week.
    ///   - end: When the schedule ends.
    public static func weekly(
        every weeks: Int = 1,
        on weekdays: Locale.Weekday...,
        at times: LocalTime...,
        lasting duration: Duration? = nil,
        starting start: Start = .whenRegistered,
        ending end: End = .never
    ) -> TaskSchedule {
        TaskSchedule(rhythm: .weekly(every: weeks, weekdays: Set(weekdays)), times: times, duration: duration, start: start, end: end)
    }

    /// A task that is due every month, or every few months.
    ///
    /// - Parameters:
    ///   - months: The number of months from one due month to the next.
    ///   - day: The day of the month, from 1 to 31. In a shorter month, the task is due on the last day.
    ///       Without one, it is the day of the start date.
    ///   - times: The times on each due day. Without any, the task takes the whole day.
    ///   - duration: How long an occurrence lasts. Without a duration, it lasts until the end of its day.
    ///   - start: The date from which the schedule counts. The month that contains it is the first due month.
    ///   - end: When the schedule ends.
    public static func monthly(
        every months: Int = 1,
        onDay day: Int? = nil,
        at times: LocalTime...,
        lasting duration: Duration? = nil,
        starting start: Start = .whenRegistered,
        ending end: End = .never
    ) -> TaskSchedule {
        TaskSchedule(rhythm: .monthly(every: months, day: day), times: times, duration: duration, start: start, end: end)
    }

    /// A task that is due every year, or every few years, on the day and the month of the start date.
    ///
    /// - Parameters:
    ///   - years: The number of years from one due day to the next.
    ///   - times: The times on each due day. Without any, the task takes the whole day.
    ///   - duration: How long an occurrence lasts. Without a duration, it lasts until the end of its day.
    ///   - start: The date from which the schedule counts.
    ///   - end: When the schedule ends.
    public static func yearly(
        every years: Int = 1,
        at times: LocalTime...,
        lasting duration: Duration? = nil,
        starting start: Start = .whenRegistered,
        ending end: End = .never
    ) -> TaskSchedule {
        TaskSchedule(rhythm: .yearly(every: years), times: times, duration: duration, start: start, end: end)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskSchedule {
    /// The largest number of days, weeks, months or years between two due days, which is the limit of FHIR's `positiveInt`.
    static let largestInterval = Int(Int32.max)
    /// All durations are shorter than this.
    private static let durationLimit = Duration.seconds(Int64(Int32.max))

    /// The reason why this schedule can't be stored, if there is one.
    var problem: String? {
        switch rhythm {
        case .once:
            if times.count > 1 {
                return "A task that is due once can only have one time."
            }
            if end != .never {
                return "A task that is due once can't have an end."
            }
        case .daily(let interval), .weekly(let interval, _), .yearly(let interval), .monthly(let interval, _):
            guard (1...Self.largestInterval).contains(interval) else {
                return "A task can't be due every \(interval) days, weeks, months or years."
            }
        }
        if case .monthly(_, let day?) = rhythm, !(1...31).contains(day) {
            return "A month has no day \(day)."
        }
        if Set(times).count != times.count {
            return "The same time appears twice."
        }
        if let duration, duration <= .zero || duration >= Self.durationLimit {
            return "The duration has to be more than 0 and less than 2,147,483,647 seconds."
        }
        if duration != nil, times.isEmpty {
            return "A task that takes the whole day can't have a duration."
        }
        if case .after(let count) = end, count < 1 || !count.isMultiple(of: max(times.count, 1)) {
            return "A task that is due \(times.count) times a day can't end after \(count) occurrences."
        }
        return nil
    }

    /// The last date on which the task can be due, or `nil` if the schedule doesn't end.
    func lastDay(startDate: LocalDate) -> LocalDate? {
        switch end {
        case .never:
            nil
        case .on(let date):
            date
        case .after(let count):
            DueDates(rhythm: rhythm, startDate: startDate).date(at: count / max(times.count, 1) - 1)
        }
    }

    /// How often the task is due on each date of a range. Dates on which it isn't due are left out.
    ///
    /// - Parameters:
    ///   - range: The range of dates.
    ///   - startDate: The date from which the schedule counts.
    package func numberOfOccurrences(in range: ClosedRange<LocalDate>, startDate: LocalDate) -> [LocalDate: Int] {
        guard let range = ActivePeriod(firstDay: range.lowerBound, lastDay: lastDay(startDate: startDate)).clamped(to: range) else {
            return [:]
        }
        let dates = DueDates(rhythm: rhythm, startDate: startDate).dates(in: range)
        return Dictionary(uniqueKeysWithValues: dates.map { ($0, max(times.count, 1)) })
    }
    /// The date of the last occurrence, or `nil` if there is one on a date or later.
    ///
    /// - Parameters:
    ///   - date: The date.
    ///   - startDate: The date from which the schedule counts.
    package func lastOccurrence(ifOverOn date: LocalDate, startDate: LocalDate) -> LocalDate? {
        let dueDates = DueDates(rhythm: rhythm, startDate: startDate)
        guard let lastDay = lastDay(startDate: startDate), startDate <= lastDay, dueDates.first(notBefore: date).map({ $0 > lastDay }) ?? true else {
            return nil
        }
        return dueDates.dates(in: startDate...lastDay).last
    }

    /// Whether the task is due on the same dates from a date on, if the schedule counts from an earlier one.
    ///
    /// - Parameters:
    ///   - earlierDate: The earlier date.
    ///   - startDate: The date.
    package func hasSameOccurrences(countingFrom earlierDate: LocalDate, asFrom startDate: LocalDate) -> Bool {
        let isOnSameDay = switch rhythm {
        case .once: false
        case .daily, .weekly, .monthly(_, .some): true
        // In short months, the 31st and the 30th are the same day, but not in others.
        case .monthly(_, nil), .yearly: earlierDate.day == startDate.day
        }
        return isOnSameDay
            && DueDates(rhythm: rhythm, startDate: earlierDate).contains(startDate)
            && lastDay(startDate: earlierDate) == lastDay(startDate: startDate)
    }
}
