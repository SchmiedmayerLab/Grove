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
import ModelsR4
import Testing


@Suite
@MainActor
struct StatusTests {
    // No computer that runs the tests is there, so they notice if something uses its own time zone.
    nonisolated private static let timeZone = TimeZone(identifier: "Pacific/Kiritimati") ?? .gmt
    nonisolated private static let day: LocalDate = "2027-01-05"

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func scheduler(at time: LocalTime = "08:00") -> FHIRScheduler {
        FHIRScheduler(
            identifierSystem: "https://example.org/tasks",
            backend: OnDeviceSchedulerBackend(persistence: .inMemory),
            environment: FHIRScheduler.Environment(now: { timeZone.date(of: day, at: time) }, timeZone: { timeZone })
        )
    }

    /// An occurrence that starts at 9:00.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func occurrence(
        _ policy: TaskDefinition.CompletionPolicy,
        lasting duration: Swift.Duration = .seconds(1800),
        in scheduler: FHIRScheduler
    ) async throws -> TaskOccurrence {
        let schedule = TaskSchedule.once(on: day, at: "09:00", lasting: duration)
        let task = TaskDefinition(id: "bp", title: "Title", schedule: schedule, completionPolicy: policy)
        try await scheduler.setTasks([task], of: .main, revision: 1)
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
    @Test(arguments: TaskDefinition.CompletionPolicy.allCases, [Swift.Duration.seconds(1800), .seconds(17 * 3600), .seconds(50 * 3600)])
    func changesAreComplete(policy: TaskDefinition.CompletionPolicy, duration: Swift.Duration) async throws {
        let scheduler = Self.scheduler(at: "09:10")
        let open = try await Self.occurrence(policy, lasting: duration, in: scheduler)
        try await scheduler.complete(open)
        let done = try #require(scheduler.occurrences(on: Self.day).first)
        for occurrence in [open, done] {
            let start = Self.timeZone.start(of: Self.day.adding(days: -1))
            var status = TaskTile.Status(of: occurrence, at: start, in: Self.timeZone)
            var nextChange = TaskTile.Status.nextChange(of: occurrence, after: start, in: Self.timeZone)
            for quarter in 1...(5 * 24 * 4) {
                let date = start.addingTimeInterval(TimeInterval(quarter * 900))
                if let change = nextChange, change <= date {
                    status = TaskTile.Status(of: occurrence, at: date, in: Self.timeZone)
                    nextChange = TaskTile.Status.nextChange(of: occurrence, after: date, in: Self.timeZone)
                }
                #expect(TaskTile.Status(of: occurrence, at: date, in: Self.timeZone) == status, "\(date)")
            }
            #expect(nextChange == nil)
        }
    }

    /// Once the user can't complete an occurrence any more, it is missed, even if it isn't over yet.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func occurrenceThatLastsLongerThanItCanBeCompleted() async throws {
        let occurrence = try await Self.occurrence(.sameDay, lasting: .seconds(50 * 3600), in: Self.scheduler())
        let nextDay = Self.timeZone.start(of: Self.day.adding(days: 1))
        #expect(!occurrence.isMissed(at: nextDay, in: Self.timeZone))
        #expect(TaskTile.Status(of: occurrence, at: nextDay, in: Self.timeZone) == .missed)
    }

    /// Taking back a completion that can't be repeated would turn a done task into a missed one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoingADoneOccurrence() async throws {
        let scheduler = Self.scheduler(at: "09:10")
        let open = try await Self.occurrence(.during, in: scheduler)
        try await scheduler.complete(open)
        let done = try #require(scheduler.occurrences(on: Self.day).first)
        let start = open.start(in: Self.timeZone)
        #expect(TaskTile.Status(of: done, at: start, in: Self.timeZone) == .done(canBeUndone: true))
        #expect(TaskTile.Status(of: done, at: start.addingTimeInterval(1800), in: Self.timeZone) == .done(canBeUndone: false))
        // Only the app knows what belongs to a result.
        try await scheduler.complete(done, result: Reference(reference: "Observation/1"))
        let withResult = try #require(scheduler.occurrences(on: Self.day).first)
        #expect(TaskTile.Status(of: withResult, at: start, in: Self.timeZone) == .done(canBeUndone: false))
    }

    /// If the task has moved to another time since, the occurrence would disappear without a way to complete it again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoingAnOccurrenceThatTheTaskDoesNotHaveAnyMore() async throws {
        let scheduler = Self.scheduler(at: "09:10")
        try await scheduler.complete(try await Self.occurrence(.anytime, in: scheduler))
        let moved = TaskDefinition(id: "bp", title: "Title", schedule: .once(on: Self.day, at: "14:00"), completionPolicy: .anytime)
        try await scheduler.setTasks([moved], of: .main, revision: 2)
        let occurrences = scheduler.occurrences(on: Self.day)
        let statuses = occurrences.map { TaskTile.Status(of: $0, at: $0.start(in: Self.timeZone), in: Self.timeZone) }
        #expect(statuses == [.done(canBeUndone: false), .open(isAllowedNow: true)])
    }

    /// A server can close an occurrence. The user can't complete it then, whatever the policy says.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func closedOccurrence() async throws {
        let open = try await Self.occurrence(.anytime, in: Self.scheduler())
        for (state, expected) in [(TaskOccurrence.State.skipped, TaskTile.Status.skipped), (.failed, .failed)] {
            let occurrence = TaskOccurrence(
                id: open.id,
                state: state,
                title: open.title,
                instructions: nil,
                version: open.version,
                completions: [],
                skips: [],
                statusReason: nil,
                completionPolicy: open.completionPolicy,
                duration: open.duration,
                isOpenIfUndone: true,
                shownVersionID: open.shownVersionID,
                subject: open.subject
            )
            #expect(TaskTile.Status(of: occurrence, at: open.start(in: Self.timeZone), in: Self.timeZone) == expected)
        }
    }

    /// An error of the database, for example, says nothing to the user. The errors of the scheduler already have a text.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func errorsWhileStoring() async {
        await #expect(throws: ReadableError.notStored) {
            try await store { throw CocoaError(.fileWriteOutOfSpace) }
        }
        await #expect(throws: FHIRScheduler.CompletionError.notAllowedNow) {
            try await store { throw FHIRScheduler.CompletionError.notAllowedNow }
        }
    }
}
