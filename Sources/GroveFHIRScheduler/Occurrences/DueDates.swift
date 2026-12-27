//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// The dates on which a schedule is due, without its active period.
///
/// This implements the table in "One version" of `docs/fhir-scheduler/occurrences.md`. The rules are the same on every platform, so they
/// are written out here instead of using `Calendar`, which differs from them, for example for a monthly task on the 31st (R9).
@available(iOS 18, macOS 15, watchOS 11, *)
struct DueDates: Hashable, Sendable {
    let rhythm: TaskSchedule.Rhythm
    let startDate: LocalDate

    /// Rounds a number that isn't negative.
    private static func roundUp(_ value: Int64, toMultipleOf divisor: Int64) -> Int64 {
        let remainder = value % divisor
        return remainder == 0 ? value : value - remainder + divisor
    }

    /// Whether the schedule is due on a date.
    func contains(_ date: LocalDate) -> Bool {
        guard date >= startDate else {
            return false
        }
        switch rhythm {
        case .once:
            return date == startDate
        case .daily(let interval):
            return (date.dayNumber - startDate.dayNumber).isMultiple(of: Int64(interval))
        case let .weekly(interval, weekdays):
            let weeks = (date.mondayNumber - startDate.mondayNumber) / 7
            return weeks.isMultiple(of: Int64(interval)) && dueWeekdays(weekdays).contains(date.daysSinceMonday)
        case let .monthly(interval, day):
            return isDue(date, everyMonths: Int64(interval), onDay: day ?? startDate.day)
        case .yearly(let interval):
            return isDue(date, everyMonths: 12 * Int64(interval), onDay: startDate.day)
        }
    }

    /// The first due date that isn't before `date`.
    func first(notBefore date: LocalDate) -> LocalDate? {
        let date = max(date, startDate)
        switch rhythm {
        case .once:
            return date == startDate ? date : nil
        case .daily(let interval):
            let days = date.dayNumber - startDate.dayNumber
            return LocalDate(dayNumber: startDate.dayNumber + Self.roundUp(days, toMultipleOf: Int64(interval)))
        case let .weekly(interval, weekdays):
            let weekdays = dueWeekdays(weekdays)
            let weeks = (date.mondayNumber - startDate.mondayNumber) / 7
            let dueWeeks = Self.roundUp(weeks, toMultipleOf: Int64(interval))
            if dueWeeks == weeks, let weekday = weekdays.first(where: { $0 >= date.daysSinceMonday }) {
                return LocalDate(dayNumber: date.mondayNumber + Int64(weekday))
            }
            let next = dueWeeks == weeks ? weeks + Int64(interval) : dueWeeks
            return LocalDate(dayNumber: startDate.mondayNumber + 7 * next + Int64(weekdays[0]))
        case let .monthly(interval, day):
            return first(notBefore: date, everyMonths: Int64(interval), onDay: day ?? startDate.day)
        case .yearly(let interval):
            return first(notBefore: date, everyMonths: 12 * Int64(interval), onDay: startDate.day)
        }
    }

    /// The due date with a number, counted from 0 at the start date.
    ///
    /// If the number is too large for the years that FHIR can express, this is the last date that has a number.
    func date(at index: Int) -> LocalDate? {
        var date = first(notBefore: startDate)
        for _ in 0..<max(index, 0) {
            guard let next = date.flatMap({ first(notBefore: $0.adding(days: 1)) }), next != date else {
                return date
            }
            date = next
        }
        return date
    }

    /// The due dates in a range, in ascending order.
    func dates(in range: ClosedRange<LocalDate>) -> [LocalDate] {
        var dates: [LocalDate] = []
        var next = first(notBefore: range.lowerBound)
        while let date = next, date <= range.upperBound {
            dates.append(date)
            next = date < range.upperBound ? first(notBefore: date.adding(days: 1)) : nil
        }
        return dates
    }

    /// The due days of the week as days since Monday, in ascending order. There is always at least one.
    private func dueWeekdays(_ weekdays: Set<Locale.Weekday>) -> [Int] {
        weekdays.isEmpty ? [startDate.daysSinceMonday] : weekdays.map(\.daysSinceMonday).sorted()
    }

    private func isDue(_ date: LocalDate, everyMonths interval: Int64, onDay day: Int) -> Bool {
        let month = date.monthNumber
        return (month - startDate.monthNumber).isMultiple(of: interval) && date == LocalDate(monthNumber: month, day: day)
    }

    private func first(notBefore date: LocalDate, everyMonths interval: Int64, onDay day: Int) -> LocalDate? {
        let month = date.monthNumber
        let dueMonth = startDate.monthNumber + Self.roundUp(month - startDate.monthNumber, toMultipleOf: interval)
        let candidate = LocalDate(monthNumber: dueMonth, day: day)
        return candidate.map { $0 < date } == true ? LocalDate(monthNumber: dueMonth + interval, day: day) : candidate
    }
}
