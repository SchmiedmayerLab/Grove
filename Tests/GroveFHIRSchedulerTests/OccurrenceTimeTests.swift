//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import ModelsR4
import Testing


/// Tests what depends on the current time and the time zone of the device.
@Suite
struct OccurrenceTimeTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func occurrence(
        on date: LocalDate,
        at time: LocalTime? = nil,
        lasting duration: Swift.Duration? = nil,
        isDone: Bool = false
    ) throws -> TaskOccurrence {
        let system = "https://example.org/tasks"
        let schedule = TaskSchedule(rhythm: .once, times: time.map { [$0] } ?? [], duration: duration, start: .on(date))
        let planner = RegistrationPlanner(subject: "Patient/x", identifierSystem: system, today: date, now: "2020-01-01T00:00:00Z")
        let task = TaskDefinition(id: "x", title: "x", schedule: schedule)
        let plan = planner.plan(registering: [task], as: FHIRScheduler.TaskSetRevision(set: "https://example.org/set", run: 1, revision: 1), in: SchedulerState())
        var store = ResourceStore()
        for changes in plan.units {
            try store.apply(changes)
        }
        if isDone {
            let id = TaskOccurrence.ID(task: TaskIdentifier(system: system, value: "x"), date: date, time: time)
            let completion = ModelsR4.Task(completing: id, id: "c", versionID: "x", subject: "Patient/x", at: "2020-01-01T00:00:00Z", result: nil)
            try store.apply([.complete(completion)])
        }
        return try #require(SchedulerState(store.snapshot(generation: 0)).occurrences(in: date...date).first)
    }

    private static func date(_ text: String) throws -> Date {
        try Date(text, strategy: .iso8601)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func startAndEnd() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let wholeDay = try Self.occurrence(on: "2027-01-04")
        #expect(wholeDay.start(in: berlin) == (try Self.date("2027-01-03T23:00:00Z")))
        #expect(wholeDay.end(in: berlin) == (try Self.date("2027-01-04T23:00:00Z")))
        // This day has 25 hours.
        let longDay = try Self.occurrence(on: "2027-10-31", at: "01:00")
        #expect(longDay.end(in: berlin) == (try Self.date("2027-10-31T23:00:00Z")))
        // A duration is measured in elapsed time, so this one ends at 2:30 for the second time.
        let withDuration = try Self.occurrence(on: "2027-10-31", at: "01:30", lasting: .hours(2))
        #expect(withDuration.start(in: berlin) == (try Self.date("2027-10-30T23:30:00Z")))
        #expect(withDuration.end(in: berlin) == (try Self.date("2027-10-31T01:30:00Z")))
        // In Greenland, the clocks go forward from 23:00 to midnight, so this time doesn't exist on this day.
        let nuuk = try #require(TimeZone(identifier: "America/Nuuk"))
        let skipped = try Self.occurrence(on: "2027-03-27", at: "23:30")
        #expect(skipped.end(in: nuuk) >= skipped.start(in: nuuk))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func missedOccurrences() throws {
        let kiritimati = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        let occurrence = try Self.occurrence(on: "2027-01-05", at: "09:00", lasting: .minutes(30))
        #expect(!occurrence.isMissed(at: try Self.date("2027-01-04T19:29:59Z"), in: kiritimati))
        #expect(occurrence.isMissed(at: try Self.date("2027-01-04T19:30:00Z"), in: kiritimati))
        #expect(!occurrence.isMissed(at: try Self.date("2027-01-04T19:30:00Z"), in: .gmt))
        let done = try Self.occurrence(on: "2027-01-05", at: "09:00", lasting: .minutes(30), isDone: true)
        #expect(!done.isMissed(at: try Self.date("2027-02-01T00:00:00Z"), in: kiritimati))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func policiesUseTheLocalTime() throws {
        let kiritimati = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        let occurrence = try Self.occurrence(on: "2027-01-05", at: "09:00", lasting: .minutes(30))
        func allowed(at text: String) throws -> [TaskDefinition.CompletionPolicy] {
            let now = try Self.date(text)
            return TaskDefinition.CompletionPolicy.allCases.filter { $0.allowsCompletion(of: occurrence, at: now, in: kiritimati) }
        }
        // Midnight of 5 January is 10:00 on 4 January in UTC, and 9:00 is 19:00.
        #expect(try allowed(at: "2027-01-04T09:59:59Z") == [.anytime])
        #expect(try allowed(at: "2027-01-04T10:00:00Z") == [.anytime, .sameDay])
        #expect(try allowed(at: "2027-01-04T19:00:00Z") == TaskDefinition.CompletionPolicy.allCases)
        #expect(try allowed(at: "2027-01-04T19:30:00Z") == [.anytime, .sameDay, .afterStart, .sameDayAfterStart])
        #expect(try allowed(at: "2027-01-05T10:00:00Z") == [.anytime, .afterStart])
    }
}
