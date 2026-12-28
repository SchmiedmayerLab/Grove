//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
@testable import GroveFHIRSchedulerUI
import Testing


@Suite
@MainActor
struct StatusTests {
    nonisolated private static let timeZone = TimeZone.gmt
    nonisolated private static let day: LocalDate = "2027-01-05"

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func scheduler(at time: LocalTime = "08:00") -> FHIRScheduler {
        FHIRScheduler(
            identifierSystem: "https://example.org/tasks",
            backend: InMemorySchedulerBackend(),
            environment: FHIRScheduler.Environment(now: { timeZone.date(of: day, at: time) }, timeZone: { timeZone })
        )
    }

    /// An occurrence from 9:00 to 9:30.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func occurrence(_ policy: TaskDefinition.CompletionPolicy, in scheduler: FHIRScheduler) async throws -> TaskOccurrence {
        let schedule = TaskSchedule.once(on: day, at: "09:00", lasting: .seconds(1800))
        let task = TaskDefinition(id: "bp", title: "Title", schedule: schedule, completionPolicy: policy)
        try await scheduler.register([task], as: "https://example.org/set", revision: 1)
        return try #require(scheduler.occurrences(on: day).first)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func openOccurrence() async throws {
        typealias Status = TaskTile.Status
        let (later, now) = (Status.open(isAllowedNow: false), Status.open(isAllowedNow: true))
        // The day before, at 8:59, 9:00, 9:30, and at the end of the day.
        let expected: [(TaskDefinition.CompletionPolicy, [Status])] = [
            (.anytime, [now, now, now, now, now]),
            (.sameDay, [later, now, now, now, .missed]),
            (.afterStart, [later, later, now, now, now]),
            (.sameDayAfterStart, [later, later, now, now, .missed]),
            (.during, [later, later, now, .missed, .missed])
        ]
        #expect(expected.count == TaskDefinition.CompletionPolicy.allCases.count)
        for (policy, expected) in expected {
            let occurrence = try await Self.occurrence(policy, in: Self.scheduler())
            let start = Self.timeZone.date(of: Self.day, at: "09:00")
            let dates = [start.addingTimeInterval(-86_400), start.addingTimeInterval(-60), start, start.addingTimeInterval(1800), start.addingTimeInterval(15 * 3600)]
            #expect(dates.map { Status(of: occurrence, at: $0, in: Self.timeZone) } == expected, "\(policy)")
        }
    }

    /// Between the changes, the status stays the same. Otherwise, a tile would show something that isn't true any more.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: TaskDefinition.CompletionPolicy.allCases)
    func changesAreComplete(policy: TaskDefinition.CompletionPolicy) async throws {
        let occurrence = try await Self.occurrence(policy, in: Self.scheduler())
        let start = Self.timeZone.start(of: Self.day.adding(days: -1))
        var status = TaskTile.Status(of: occurrence, at: start, in: Self.timeZone)
        var nextChange = TaskTile.Status.nextChange(of: occurrence, after: start, in: Self.timeZone)
        for minute in 1...(3 * 24 * 60) {
            let date = start.addingTimeInterval(TimeInterval(minute * 60))
            if let change = nextChange, change <= date {
                status = TaskTile.Status(of: occurrence, at: date, in: Self.timeZone)
                nextChange = TaskTile.Status.nextChange(of: occurrence, after: date, in: Self.timeZone)
            }
            #expect(TaskTile.Status(of: occurrence, at: date, in: Self.timeZone) == status, "\(date)")
        }
        #expect(nextChange == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func doneOccurrenceStaysDone() async throws {
        let scheduler = Self.scheduler(at: "09:10")
        try await scheduler.complete(try await Self.occurrence(.during, in: scheduler))
        let done = try #require(scheduler.occurrences(on: Self.day).first)
        #expect(TaskTile.Status(of: done, at: .distantFuture, in: Self.timeZone) == .done)
    }
}
