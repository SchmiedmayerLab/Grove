//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveFHIRScheduler
import ModelsR4
import Testing


/// Tests how completions are imported for tasks that follow others, see "Tasks that follow others" in `docs/fhir-scheduler/migration.md`.
@Suite
struct FollowUpImportTests {
    /// A user with an ECG that is due 5 days after the last one, whose completions are imported on 1 February 2027.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private struct Device {
        static let system = "https://example.org/my-app/tasks"
        static let today: LocalDate = "2027-02-01"

        var store = ResourceStore()

        var state: SchedulerState {
            SchedulerState(store.snapshot(generation: 0), subject: "Patient/x")
        }

        /// The occurrences, such as "ecg 11 done".
        var occurrences: [String] {
            state.occurrences(in: "2027-01-01"..."2027-01-31").map { "\($0.id.task.value) \($0.date.day) \($0.state)" }
        }

        init() throws {
            let ecg = TaskSchedule.once(at: "12:00", starting: .after([.init(task: "first", days: 5), .init(task: "ecg", days: 5)]))
            let tasks = [
                TaskDefinition(id: "first", title: "First", schedule: .once(on: "2027-01-02", at: "12:00"), firstDay: "2027-01-01"),
                TaskDefinition(id: "ecg", title: "ECG", schedule: ecg, firstDay: "2027-01-01")
            ]
            let planner = RegistrationPlanner(
                subject: "Patient/x",
                identifierSystem: Self.system,
                today: Self.today,
                now: try ExchangeInstant.fhirDateTime(TimeZone.gmt.date(of: Self.today, at: "12:00"))
            )
            let revision = FHIRScheduler.TaskSetRevision(set: "https://example.org/my-app/task-sets/main", run: 1, revision: 1)
            for changes in planner.plan(registering: tasks, as: revision, in: state).units {
                try store.apply(changes)
            }
        }

        /// A completion on a day of January at 18:00.
        ///
        /// - Parameters:
        ///   - date: The day on which it was due.
        ///   - trigger: The day on which the user did the one before.
        static func completion(
            _ id: String,
            of task: String = "ecg",
            due date: Int,
            on day: Int,
            after trigger: Int? = nil,
            reason: String? = nil,
            timeZone: TimeZone = .gmt
        ) throws -> EarlierCompletion {
            func time(on day: Int, hour: Int) throws -> Date {
                TimeZone.gmt.date(of: try #require(LocalDate(year: 2027, month: 1, day: day)), at: try #require(LocalTime(hour: hour, minute: 0, second: 0)))
            }
            // On a real device, each event has versions of its own.
            let version = try time(on: 1, hour: 0).addingTimeInterval(TimeInterval(id.utf8.first ?? 0))
            return EarlierCompletion(
                id: id,
                task: task,
                date: LocalDate(try time(on: date, hour: 12), in: timeZone),
                time: "12:00",
                completedAt: try time(on: day, hour: 18),
                timeZone: timeZone,
                origin: EarlierCompletion.Origin(task: "old", effectiveFrom: version, start: try time(on: date, hour: 12)),
                skipReason: reason.map { CodeableConcept(text: FHIRPrimitive(FHIRString($0))) },
                triggeredAt: try trigger.map { try time(on: $0, hour: 18) }
            )
        }

        /// - Parameter deleted: Completions that the device had before, and that the other scheduler has deleted.
        mutating func load(_ completions: [EarlierCompletion], first count: Int = .max, afterDeleting deleted: [EarlierCompletion] = []) throws {
            let planner = CompletionImport(
                subject: "Patient/x",
                identifierSystem: Self.system,
                today: Self.today,
                now: try ExchangeInstant.fhirDateTime(TimeZone.gmt.date(of: Self.today, at: "12:00"))
            )
            let versions = Set((completions + deleted).compactMap { EarlierVersion(of: $0.origin.task, from: $0.origin.effectiveFrom) })
            let resources = planner.resources(for: completions, versions: versions, in: state)
            try store.apply(resources.prefix(count).map(FHIRScheduler.Change.init(storing:)))
        }
    }

    /// A user whose ECG gets other schedules, each on a certain day.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func device(_ schedules: [(LocalDate, TaskSchedule)]) throws -> Device {
        var device = try Device()
        device.store = ResourceStore()
        for (index, (today, schedule)) in schedules.enumerated() {
            let now = try ExchangeInstant.fhirDateTime(TimeZone.gmt.date(of: today, at: "08:00"))
            let planner = RegistrationPlanner(subject: "Patient/x", identifierSystem: Device.system, today: today, now: now)
            let revision = FHIRScheduler.TaskSetRevision(set: "https://example.org/my-app/task-sets/main", run: 1, revision: index)
            let tasks = [
                TaskDefinition(id: "first", title: "First", schedule: .once(on: "2027-01-09", at: "12:00")),
                TaskDefinition(id: "ecg", title: "\(index)", schedule: schedule)
            ]
            for changes in planner.plan(registering: tasks, as: revision, in: device.state).units {
                try device.store.apply(changes)
            }
        }
        return device
    }

    /// Each one leads to the next one, so they have to be imported in the right order, and not in the order of their ids.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func seriesOfCompletions() throws {
        let completions = [
            try Device.completion("a", due: 13, on: 13, after: 8),
            try Device.completion("b", due: 7, on: 8, after: 2, reason: "No watch"),
            try Device.completion("c", of: "first", due: 2, on: 2),
            // It was done early.
            try Device.completion("d", due: 18, on: 15, after: 13)
        ]
        var device = try Device()
        try device.load(completions)
        #expect(device.occurrences == ["first 2 done", "ecg 7 skipped", "ecg 13 done", "ecg 18 done", "ecg 20 open"])
        #expect(device.state.unsupported.isEmpty)
        // Nothing is imported twice, and an import that was interrupted gives the same result.
        try device.load(completions)
        #expect(device.store.count == 6)
        for count in 1...3 {
            var interrupted = try Device()
            try interrupted.load(completions, first: count)
            #expect(interrupted.store.count == 2 + count)
            try interrupted.load(completions)
            #expect(interrupted.occurrences == device.occurrences)
        }
    }

    /// The old scheduler has used another number of days. Its dates are wrong then, but the last completion still leads to the next one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func otherNumberOfDays() throws {
        var device = try Device()
        try device.load([
            try Device.completion("a", of: "first", due: 2, on: 2),
            try Device.completion("b", due: 5, on: 5, after: 2),
            try Device.completion("c", due: 8, on: 8, after: 5)
        ])
        #expect(device.occurrences == ["first 2 done", "ecg 7 done", "ecg 10 done", "ecg 13 open"])
    }

    /// The completion before it is missing. It must not count for another one that the user hasn't done.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func missingTrigger() throws {
        var device = try Device()
        try device.load([
            try Device.completion("a", of: "first", due: 2, on: 2),
            try Device.completion("b", due: 17, on: 17, after: 12)
        ])
        #expect(device.occurrences == ["first 2 done", "ecg 7 open", "ecg 17 done", "ecg 22 open"])
        // Nothing says when the one before was done.
        try device.load([try Device.completion("c", due: 27, on: 27)])
        #expect(device.occurrences == ["first 2 done", "ecg 7 open", "ecg 17 done", "ecg 22 open", "ecg 27 done"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatRepeatsNow() throws {
        var device = try Self.device([("2027-01-01", .once(starting: .after("first", days: 5))), ("2027-01-10", .daily(at: "09:00", "12:00"))])
        try device.load([try Device.completion("a", due: 20, on: 20)])
        let occurrences = device.state.occurrences(in: "2027-01-20"..."2027-01-20")
        #expect(occurrences.map(\.time) == ["09:00", "12:00"])
        #expect(occurrences.map(\.state) == [.open, .done])
        // It is kept as it was, if the task followed others at that time.
        try device.load([try Device.completion("b", due: 5, on: 5)])
        #expect(device.state.occurrences(in: "2027-01-05"..."2027-01-05").map(\.time) == ["12:00"])
    }

    /// The old scheduler can't tell a fixed date from one that depends on something else.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatFollowsOthersNow() throws {
        var device = try Self.device([
            ("2027-01-01", .once(on: "2027-01-08", at: "12:00")),
            ("2027-01-10", .once(at: "12:00", starting: .after("first", days: 5)))
        ])
        try device.load([try Device.completion("a", due: 8, on: 8, after: 1)])
        #expect(device.occurrences == ["ecg 8 done", "first 9 open"])
    }

    /// The user did the same tasks on two devices, and one of them later than the other. It doesn't matter which one imports its completions first.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func twoDevices(isReversed: Bool) throws {
        let triggers = TaskSchedule.Start.after([.init(task: "first", days: 1), .init(task: "ecg", days: 1)])
        var device = try Self.device([("2027-01-01", .once(at: "12:00", starting: triggers))])
        let completions = [
            [try Device.completion("a", of: "first", due: 9, on: 9), try Device.completion("b", due: 10, on: 10, after: 9, reason: "No watch")],
            [try Device.completion("c", of: "first", due: 9, on: 9), try Device.completion("d", due: 10, on: 10, after: 9)]
        ]
        for completions in isReversed ? completions.reversed() : completions {
            try device.load(completions)
        }
        #expect(device.occurrences == ["first 9 done", "ecg 10 done", "ecg 11 open"])
    }

    /// The user skipped an ECG, and got another one on the same day. The other scheduler has then deleted that they skipped the first one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionThatWasDeletedAfterItsImport() throws {
        let triggers = TaskSchedule.Start.after([.init(task: "first", days: 5), .init(task: "other", days: 7)])
        var device = try Self.device([("2027-01-01", .once(at: "12:00", starting: triggers))])
        let first = try Device.completion("a", of: "first", due: 9, on: 9)
        let skipped = try Device.completion("b", due: 14, on: 9, after: 9, reason: "No watch")
        try device.load([first, skipped])
        let other = TaskOccurrence.ID(task: TaskIdentifier(system: Device.system, value: "other"), date: "2027-01-09", time: nil)
        let task = ModelsR4.Task(status: .completed, of: other, id: "other", versionID: "x", subject: "Patient/x", at: "2027-01-09T19:00:00Z")
        try device.store.apply([.complete(task)])
        try device.load([first, try Device.completion("c", due: 16, on: 16, after: 9)], afterDeleting: [skipped])
        #expect(device.occurrences == ["other 9 done", "first 9 done", "ecg 14 skipped", "ecg 16 done"])
    }

    /// If only the first completion was stored before the import was interrupted, the second one still gets the same occurrence.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [0, 1])
    func interruptedImportOfAFixedDate(count: Int) throws {
        var device = try Self.device([
            ("2027-01-01", .once(on: "2027-01-08", at: "12:00")),
            ("2027-01-05", .once(on: "2027-01-13", at: "12:00")),
            ("2027-01-09", .once(at: "12:00", starting: .after("first", days: 4)))
        ])
        let first = try Device.completion("a", of: "first", due: 9, on: 9)
        try device.load(count == 0 ? [] : [first])
        try device.load([first, try Device.completion("b", due: 8, on: 8, after: 1)])
        #expect(device.occurrences == ["ecg 8 done", "first 9 done", "ecg 13 open"])
    }

    /// The user did the first one in Los Angeles, where it was still the day before, and has registered the tasks in Auckland.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func otherTimeZone() throws {
        let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))
        var device = try Device()
        try device.load([try Device.completion("a", of: "first", due: 2, on: 2)])
        try device.load([try Device.completion("b", due: 7, on: 7, after: 2, timeZone: auckland)])
        #expect(device.occurrences == ["first 2 done", "ecg 7 done", "ecg 13 open"])
    }

    /// The second one is a day away in this time zone, but its nearest occurrence belongs to the first one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func occurrenceIsNotUsedTwice() throws {
        let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))
        var device = try Device()
        try device.load([try Device.completion("a", of: "first", due: 2, on: 2)])
        try device.load([
            try Device.completion("b", due: 7, on: 3, after: 1, timeZone: auckland),
            try Device.completion("c", due: 7, on: 5, after: 2, timeZone: auckland)
        ])
        // The first one was done early, so another one is due on 9 January.
        #expect(device.occurrences == ["first 2 done", "ecg 7 done", "ecg 9 done", "ecg 11 open"])
    }
}
