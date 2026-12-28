//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
@testable import GroveScheduler
@testable import GroveSchedulerMigration
import Testing


/// Tests on which date an event that takes the whole day is, if it was completed while the user was in another time zone.
@Suite
@MainActor
struct WholeDayTests {
    /// What the recurrence rule of a task contains. The old scheduler takes the rest from the start.
    enum Rule: CaseIterable, Sendable {
        case daily, everyThreeDays, everyThreeDaysWithHour
        case weekly, weeklyWithTime, twoWeekdays, twoWeekdaysWithTime, twoWeekdaysWithMinutes
        case monthly, twoDaysOfTheMonth, twoDaysOfTheMonthWithTime
        case yearly

        @available(iOS 18, macOS 15, watchOS 11, *)
        func recurrence(_ calendar: Calendar) -> Calendar.RecurrenceRule { // swiftlint:disable:this cyclomatic_complexity
            let weekdays: [Calendar.RecurrenceRule.Weekday] = [.every(.monday), .every(.tuesday)]
            return switch self {
            case .daily: .daily(calendar: calendar)
            case .everyThreeDays: .daily(calendar: calendar, interval: 3)
            case .everyThreeDaysWithHour: .daily(calendar: calendar, interval: 3, hours: [20])
            case .weekly: .weekly(calendar: calendar, interval: 2)
            case .weeklyWithTime: .weekly(calendar: calendar, hours: [20], minutes: [0], seconds: [0])
            case .twoWeekdays: .weekly(calendar: calendar, weekdays: weekdays)
            case .twoWeekdaysWithTime: .weekly(calendar: calendar, weekdays: weekdays, hours: [20], minutes: [0], seconds: [0])
            case .twoWeekdaysWithMinutes: .weekly(calendar: calendar, weekdays: weekdays, minutes: [45])
            case .monthly: .monthly(calendar: calendar)
            case .twoDaysOfTheMonth: .monthly(calendar: calendar, daysOfTheMonth: [1, 2])
            case .twoDaysOfTheMonthWithTime: .monthly(calendar: calendar, daysOfTheMonth: [1, 2], hours: [9], minutes: [0], seconds: [0])
            case .yearly: .yearly(calendar: calendar)
            }
        }
    }

    /// The events that the old scheduler shows on a device: it moves the start to midnight there, and then every event.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func events(of recurrence: Calendar.RecurrenceRule, from start: Date, on device: TimeZone, days: Int) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = device
        let deviceStart = calendar.startOfDay(for: start)
        let end = start.addingTimeInterval(TimeInterval(days) * 86_400)
        return recurrence.recurrences(of: deviceStart, in: deviceStart..<end).map { calendar.startOfDay(for: $0) }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// No time zone is more than 14 hours ahead of GMT, or 12 hours behind it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Rule.allCases)
    func completedInAnotherTimeZone(rule: Rule) throws {
        for homeOffset in [-8, 0, 1, 9] {
            let home = try #require(TimeZone(secondsFromGMT: homeOffset * 3600))
            let recurrence = rule.recurrence(Self.calendar(in: home))
            // A Monday, on which all of these tasks are due.
            let start = home.start(of: "2026-06-01")
            let expected = Self.events(of: recurrence, from: start, on: home, days: 40).map { LocalDate($0, in: home) }
            #expect(expected.first == "2026-06-01")
            let times = EventTimes(try Device.wholeDays(startingAt: start, recurrence))
            #expect(times.firstDate == "2026-06-01")
            for offset in stride(from: -12, through: 14, by: 0.5) {
                let device = try #require(TimeZone(secondsFromGMT: Int(offset * 3600)))
                let dates = Self.events(of: recurrence, from: start, on: device, days: 30).map(times.date(of:))
                // The time of the first event can already be over at the midnight from which the old scheduler counts there.
                #expect(dates == Array(expected.drop { $0 < dates[0] }.prefix(dates.count)), "from \(homeOffset) to \(offset)")
                #expect(expected.prefix(2).contains(dates[0]))
            }
        }
    }

    /// The user completes the events of more than a year, and is still in the same time zone when the task moves. The clocks change there and at home.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Rule.allCases)
    func clockChanges(rule: Rule) throws {
        let timeZones = try ["GMT", "Europe/London", "Europe/Berlin", "America/New_York", "America/Los_Angeles", "Asia/Tokyo", "Australia/Sydney"]
            .map { try #require(TimeZone(identifier: $0)) }
        for (home, startDate) in timeZones.flatMap({ home in ["2026-01-05", "2026-06-01"].map { (home, $0 as LocalDate) } }) {
            let recurrence = rule.recurrence(Self.calendar(in: home))
            let start = home.start(of: startDate)
            let schedule = try Device.wholeDays(startingAt: start, recurrence)
            let expected = Set(Self.events(of: recurrence, from: start, on: home, days: 440).map { LocalDate($0, in: home) })
            for device in timeZones {
                let times = EventTimes(schedule, currentTimeZone: device)
                // When the clocks change, the old scheduler can show two events at the same midnight. Only one of them can be completed.
                let events = Set(Self.events(of: recurrence, from: start, on: device, days: 430))
                // At a midnight that is the same at home, the user could also have been at home. This can count one day twice after a clock change.
                let sharedEvents = events.filter { home.start(of: LocalDate($0, in: home)) == $0 }
                for events in [sharedEvents, events.subtracting(sharedEvents)] {
                    let dates = Set(events.map(times.date(of:)))
                    #expect(dates.count == events.count, "from \(home) to \(device), \(startDate)")
                    #expect(dates.isSubset(of: expected), "from \(home) to \(device), \(startDate)")
                }
            }
        }
    }

    /// The user completes everything at home, and is somewhere else when the task moves. In Tunis, it is only the same time as in Berlin in winter.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: Rule.allCases)
    func completedAtHome(rule: Rule) throws {
        let homes = try ["GMT", "Europe/Berlin", "America/New_York", "Australia/Sydney"].map { try #require(TimeZone(identifier: $0)) }
        let timeZones = try ["GMT", "Europe/London", "Africa/Tunis", "Asia/Kolkata", "Australia/Lord_Howe", "America/Los_Angeles"]
            .map { try #require(TimeZone(identifier: $0)) }
        for (home, startDate) in homes.flatMap({ home in ["2026-01-05", "2026-06-01"].map { (home, $0 as LocalDate) } }) {
            let recurrence = rule.recurrence(Self.calendar(in: home))
            let start = home.start(of: startDate)
            let schedule = try Device.wholeDays(startingAt: start, recurrence)
            let events = Self.events(of: recurrence, from: start, on: home, days: 430)
            for timeZone in timeZones {
                let times = EventTimes(schedule, currentTimeZone: timeZone)
                #expect(events.map(times.date(of:)) == events.map { LocalDate($0, in: home) }, "from \(home), now in \(timeZone), \(startDate)")
            }
        }
    }

    /// The rule contains the hour, but takes the minute from a midnight that is at half past somewhere else.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func hourWithoutMinutes() throws {
        let kolkata = try #require(TimeZone(identifier: "Asia/Kolkata"))
        func check(_ recurrence: Calendar.RecurrenceRule, completedIn place: TimeZone, now currentTimeZone: TimeZone) throws {
            let schedule = try Device.wholeDays(startingAt: TimeZone.gmt.start(of: "2026-01-05"), recurrence)
            let times = EventTimes(schedule, currentTimeZone: currentTimeZone)
            let dates: [LocalDate] = ["2026-06-01", "2026-06-02"]
            #expect(dates.map { times.date(of: place.start(of: $0)) } == dates)
        }
        for timeZone in [TimeZone.gmt, kolkata] {
            try check(.daily(calendar: Self.calendar(in: .gmt), hours: [20]), completedIn: .gmt, now: timeZone)
            try check(.daily(calendar: Self.calendar(in: .gmt), hours: [9]), completedIn: kolkata, now: timeZone)
            let recurrence = Calendar.RecurrenceRule.weekly(calendar: Self.calendar(in: kolkata), weekdays: [.every(.monday), .every(.tuesday)], hours: [5])
            try check(recurrence, completedIn: .gmt, now: timeZone)
        }
    }

    /// The rule contains the minute, but takes the hour from a midnight that is at half past somewhere else.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func minutesWithoutAnHour() throws {
        let lordHowe = try #require(TimeZone(identifier: "Australia/Lord_Howe"))
        let recurrence = Rule.twoWeekdaysWithMinutes.recurrence(Self.calendar(in: .gmt))
        let start = TimeZone.gmt.start(of: "2026-01-05")
        let times = EventTimes(try Device.wholeDays(startingAt: start, recurrence), currentTimeZone: lordHowe)
        let dates = Self.events(of: recurrence, from: start, on: lordHowe, days: 180).map(times.date(of:))
        #expect(Set(dates).count == dates.count)
        #expect(dates.contains("2026-06-01") && dates.contains("2026-06-02"))
    }

    /// The rule takes its time from a midnight somewhere else, and that time doesn't exist on the day on which the clocks change.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func timeSkippedByAClockChange() throws {
        let sydney = try #require(TimeZone(identifier: "Australia/Sydney"))
        let perth = try #require(TimeZone(identifier: "Australia/Perth"))
        let eucla = try #require(TimeZone(identifier: "Australia/Eucla"))
        let schedule = try Device.wholeDays(startingAt: perth.start(of: "2026-01-01"), .daily(calendar: Self.calendar(in: sydney)))
        let times = EventTimes(schedule, currentTimeZone: eucla)
        // It is 02:15 in Sydney when a day starts in Eucla. The clocks change from 02:00 to 03:00 on October 4.
        let dates = (["2026-10-03", "2026-10-04", "2026-10-05"] as [LocalDate]).map { times.date(of: eucla.start(of: $0)) }
        #expect(dates == ["2026-10-03", "2026-10-04", "2026-10-05"])
    }

    /// The calendar of the rule can be from another time zone than the device. The events are on the dates of the rule then.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func calendarFromAnotherTimeZone() throws {
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let recurrence = Rule.twoWeekdaysWithTime.recurrence(Self.calendar(in: .gmt))
        // It ends before the next week.
        var ending = Rule.weeklyWithTime.recurrence(Self.calendar(in: .gmt))
        ending.weekdays = [.every(.monday)]
        ending.end = .afterDate(TimeZone.gmt.start(of: "2026-06-03"))
        func check(_ recurrence: Calendar.RecurrenceRule, from startDate: LocalDate, _ expected: [LocalDate]) throws {
            let start = tokyo.start(of: startDate)
            let times = EventTimes(try Device.wholeDays(startingAt: start, recurrence))
            #expect(times.firstDate == expected[0])
            #expect(Self.events(of: recurrence, from: start, on: tokyo, days: 9).map(times.date(of:)) == expected)
        }
        try check(recurrence, from: "2026-06-01", ["2026-06-01", "2026-06-02", "2026-06-08"])
        // The start is still Monday in the time zone of the rule.
        try check(ending, from: "2026-06-02", ["2026-06-01"])
    }

    /// An event can be completed years before it is due.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func eventInTheFarFuture() throws {
        let recurrence = Rule.weeklyWithTime.recurrence(Self.calendar(in: .gmt))
        let start = TimeZone.gmt.start(of: "2026-06-01")
        let times = EventTimes(try Device.wholeDays(startingAt: start, recurrence))
        let device = try #require(TimeZone(secondsFromGMT: 6 * 3600))
        let events = Self.events(of: recurrence, from: start, on: device, days: 2900)
        for index in [0, 150, 399] {
            #expect(times.date(of: events[index]) == LocalDate("2026-06-01").adding(days: 7 * index))
        }
    }

    /// The task was created on a device in another time zone than the one of its rule.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func wholeDayWithACalendarFromSomewhereElse() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let start = try #require(TimeZone(identifier: "Europe/Berlin")).start(of: "2026-03-08")
        let times = EventTimes(try Device.wholeDays(startingAt: start, .daily(calendar: calendar)))
        #expect(times.firstDate == "2026-03-08")
        #expect(times.date(of: start) == "2026-03-08")
    }

    /// The clocks change on this day, so noon isn't in the middle of it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nearestMidnightOnADayWithAClockChange() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let noon = berlin.date(of: "2026-03-29", at: "12:00")
        for (hours, date) in [(0, LocalDate("2026-03-29")), (1, "2026-03-30")] {
            let start = noon.addingTimeInterval(TimeInterval(hours * 3600))
            let times = EventTimes(try Device.wholeDays(startingAt: start, nil), currentTimeZone: berlin)
            #expect(times.firstDate == date)
            #expect(times.date(of: start) == date)
        }
    }
}
