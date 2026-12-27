//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import Testing


@Suite
struct DueDatesTests {
    /// The table in "Examples" of `docs/fhir-scheduler/occurrences.md`.
    @available(iOS 18, macOS 15, watchOS 11, *)
    static let examples: [(dueDates: DueDates, expected: [LocalDate])] = [
        (DueDates(rhythm: .weekly(every: 2, weekdays: []), startDate: "2027-01-07"), ["2027-01-07", "2027-01-21", "2027-02-04"]),
        (DueDates(rhythm: .weekly(every: 3, weekdays: [.wednesday]), startDate: "2027-01-04"), ["2027-01-06", "2027-01-27", "2027-02-17"]),
        (DueDates(rhythm: .weekly(every: 3, weekdays: [.wednesday]), startDate: "2027-01-07"), ["2027-01-27", "2027-02-17", "2027-03-10"]),
        (DueDates(rhythm: .monthly(every: 3, day: nil), startDate: "2026-11-30"), ["2026-11-30", "2027-02-28", "2027-05-30"]),
        (DueDates(rhythm: .monthly(every: 1, day: 15), startDate: "2027-01-20"), ["2027-02-15", "2027-03-15", "2027-04-15"]),
        (DueDates(rhythm: .daily(every: 3), startDate: "2027-03-01"), ["2027-03-01", "2027-03-04", "2027-03-07"]),
        (DueDates(rhythm: .yearly(every: 1), startDate: "2028-02-29"), ["2028-02-29", "2029-02-28", "2030-02-28", "2031-02-28", "2032-02-29"]),
        (DueDates(rhythm: .once, startDate: "2027-03-01"), ["2027-03-01"])
    ]

    @available(iOS 18, macOS 15, watchOS 11, *)
    static let rhythms: [TaskSchedule.Rhythm] = [
        .once,
        .daily(every: 1), .daily(every: 2), .daily(every: 17), .daily(every: TaskSchedule.largestInterval),
        .weekly(every: 1, weekdays: []), .weekly(every: 2, weekdays: [.monday]), .weekly(every: 3, weekdays: [.sunday, .tuesday]), .weekly(every: 5, weekdays: [.saturday]),
        .weekly(every: TaskSchedule.largestInterval, weekdays: [.friday]),
        .monthly(every: 1, day: nil), .monthly(every: 1, day: 31), .monthly(every: 5, day: 1), .monthly(every: 2, day: 30),
        .monthly(every: TaskSchedule.largestInterval, day: 7),
        .yearly(every: 1), .yearly(every: 3), .yearly(every: TaskSchedule.largestInterval)
    ]

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func examplesFromTheDocumentation() throws {
        for (dueDates, expected) in Self.examples {
            let last = try #require(expected.last)
            #expect(dueDates.dates(in: "2026-01-01"...last) == expected, "\(dueDates)")
        }
    }

    /// Jumping to the next due date gives the same result as looking at every single day.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nextDateAgreesWithEverySingleDay() throws {
        for startDate: LocalDate in ["2027-01-31", "2027-02-28", "2028-02-29", "2026-12-28", "2027-01-03", "2027-06-15"] {
            for rhythm in Self.rhythms {
                let dueDates = DueDates(rhythm: rhythm, startDate: startDate)
                let days = (0..<1500).map { startDate.adding(days: $0 - 40) }
                let range = try #require(days.first)...(try #require(days.last))
                #expect(dueDates.dates(in: range) == days.filter(dueDates.contains(_:)), "\(rhythm) from \(startDate)")
                for day in days.prefix(120) {
                    let next = days.first { $0 >= day && dueDates.contains($0) }
                    #expect(next == nil || dueDates.first(notBefore: day) == next)
                }
            }
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endsAtTheLastSupportedDate() {
        for rhythm in Self.rhythms {
            let dueDates = DueDates(rhythm: rhythm, startDate: "9999-12-31")
            #expect(dueDates.dates(in: "9999-12-01"...LocalDate.distantFuture).count <= 1)
            #expect(DueDates(rhythm: rhythm, startDate: "2027-01-01").date(at: .max) != nil)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endAfterANumberOfOccurrences() {
        #expect(TaskSchedule.daily(ending: .after(occurrences: 1)).lastDay(startDate: "2027-01-04") == "2027-01-04")
        #expect(TaskSchedule.daily(ending: .after(occurrences: 10)).lastDay(startDate: "2027-01-04") == "2027-01-13")
        #expect(TaskSchedule.daily(at: "08:00", "20:00", ending: .after(occurrences: 10)).lastDay(startDate: "2027-01-04") == "2027-01-08")
        // The Monday of the first week is already over on Thursday, 7 January.
        #expect(TaskSchedule.weekly(on: .monday, .friday, ending: .after(occurrences: 3)).lastDay(startDate: "2027-01-07") == "2027-01-15")
        #expect(TaskSchedule.monthly(onDay: 31, ending: .after(occurrences: 2)).lastDay(startDate: "2027-01-31") == "2027-02-28")
        #expect(TaskSchedule.daily(ending: .on("2027-02-01")).lastDay(startDate: "2027-01-04") == "2027-02-01")
        #expect(TaskSchedule.daily().lastDay(startDate: "2027-01-04") == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func invalidSchedules() {
        let invalid: [TaskSchedule] = [
            .daily(every: 0), .weekly(every: -1), .monthly(onDay: 32), .monthly(onDay: 0), .yearly(every: Int.max),
            .daily(at: "08:00", "08:00"), .daily(lasting: .minutes(5)), .daily(at: "08:00", lasting: .zero),
            .daily(at: "08:00", lasting: .seconds(-1)), .daily(at: "08:00", lasting: .seconds(Int64(Int32.max))),
            .daily(at: "08:00", "20:00", ending: .after(occurrences: 3)), .daily(ending: .after(occurrences: 0)),
            TaskSchedule(rhythm: .once, times: ["08:00", "09:00"]), TaskSchedule(rhythm: .once, end: .on("2027-01-01"))
        ]
        for schedule in invalid {
            #expect(schedule.problem != nil, "\(schedule)")
        }
        #expect(TaskSchedule.daily(at: "20:00", "08:00", lasting: .minutes(30), ending: .after(occurrences: 4)).problem == nil)
        #expect(TaskSchedule.daily(every: TaskSchedule.largestInterval, at: "08:00", lasting: .seconds(Int64(Int32.max) - 1)).problem == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func timesAreAlwaysSorted() {
        var schedule = TaskSchedule.daily(at: "20:00", "08:00")
        #expect(schedule.times == ["08:00", "20:00"])
        schedule.times = ["21:00", "09:00"]
        #expect(schedule.times == ["09:00", "21:00"])
        schedule.times.append("06:00")
        #expect(schedule.times == ["06:00", "09:00", "21:00"])
    }
}
