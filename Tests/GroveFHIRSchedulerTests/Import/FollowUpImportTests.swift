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
        ///   - trigger: The day on which the event was created, because the user did the one before.
        static func completion(
            _ id: String,
            of task: String = "ecg",
            due date: Int,
            on day: Int,
            after trigger: Int? = nil,
            reason: String? = nil,
            time: LocalTime = "12:00",
            createdEarlier seconds: TimeInterval = 0,
            timeZone: TimeZone = .gmt
        ) throws -> EarlierCompletion {
            func january(_ day: Int, hour: Int) throws -> Date {
                TimeZone.gmt.date(of: try #require(LocalDate(year: 2027, month: 1, day: day)), at: try #require(LocalTime(hour: hour, minute: 0, second: 0)))
            }
            return EarlierCompletion(
                id: id,
                task: task,
                date: LocalDate(try january(date, hour: 12), in: timeZone),
                time: time,
                completedAt: try january(day, hour: 18),
                timeZone: timeZone,
                origin: EarlierCompletion.Origin(task: "old", effectiveFrom: try january(1, hour: 0), start: try january(date, hour: 12)),
                skipReason: reason.map { CodeableConcept(text: FHIRPrimitive(FHIRString($0))) },
                createdAt: try trigger.map { try january($0, hour: 18) - seconds }
            )
        }

        mutating func load(_ completions: [EarlierCompletion], first count: Int = .max) throws {
            let planner = CompletionImport(
                subject: "Patient/x",
                identifierSystem: Self.system,
                today: Self.today,
                now: try ExchangeInstant.fhirDateTime(TimeZone.gmt.date(of: Self.today, at: "12:00"))
            )
            try store.apply(planner.resources(for: completions, in: state).prefix(count).map(FHIRScheduler.Change.init(storing:)))
        }
    }

    /// A user whose ECG gets other schedules, each on a certain day.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func device(_ schedules: [(LocalDate, TaskSchedule)]) throws -> Device {
        var device = try Device()
        device.store = ResourceStore()
        for (index, (today, schedule)) in schedules.enumerated() {
            for changes in try changes(schedule, on: today, revision: index, in: device) {
                try device.store.apply(changes)
            }
        }
        return device
    }

    /// The changes that give the ECG a schedule.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func changes(
        _ schedule: TaskSchedule,
        on today: LocalDate,
        revision: Int,
        in device: Device
    ) throws -> [[FHIRScheduler.Change]] {
        let now = try ExchangeInstant.fhirDateTime(TimeZone.gmt.date(of: today, at: "08:00"))
        let planner = RegistrationPlanner(subject: "Patient/x", identifierSystem: Device.system, today: today, now: now)
        let tasks = [
            TaskDefinition(id: "first", title: "First", schedule: .once(on: "2027-01-09", at: "12:00")),
            TaskDefinition(id: "ecg", title: "\(revision)", schedule: schedule)
        ]
        let revision = FHIRScheduler.TaskSetRevision(set: "https://example.org/my-app/task-sets/main", run: 1, revision: revision)
        return planner.plan(registering: tasks, as: revision, in: device.state).units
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
        let first = try Device.completion("a", of: "first", due: 9, on: 8)
        try device.load([first, try Device.completion("b", due: 13, on: 8, after: 8, reason: "No watch")])
        let other = try Device.completion("other", of: "other", due: 9, on: 9)
        let task = ModelsR4.Task(
            status: .completed,
            of: TaskOccurrence.ID(task: TaskIdentifier(system: Device.system, value: "other"), date: "2027-01-09", time: "12:00"),
            id: "other",
            versionID: "x",
            subject: "Patient/x",
            at: "2027-01-09T18:00:00Z"
        )
        try device.store.apply([.complete(task)])
        try device.load([first, other, try Device.completion("c", due: 16, on: 16, after: 9)])
        #expect(device.occurrences == ["first 9 done", "other 9 done", "ecg 13 skipped", "ecg 16 done"])
    }

    /// Another device has completed the ECG, and it got another day and another time since. This device's completion of the same ECG belongs to the old one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUpThatWasDoneBeforeItsScheduleChanged() throws {
        var device = try Self.device([("2027-01-01", .once(at: "12:00", starting: .after("first", days: 5)))])
        let first = try Device.completion("a", of: "first", due: 9, on: 9)
        try device.load([first, try Device.completion("b", due: 14, on: 10, after: 9)])
        for changes in try Self.changes(.daily(at: "09:00"), on: "2027-01-11", revision: 1, in: device) {
            try device.store.apply(changes)
        }
        try device.load([first, try Device.completion("c", due: 10, on: 10, after: 9)])
        let occurrences = device.state.occurrences(in: "2027-01-14"..."2027-01-14")
        #expect(occurrences.map(\.time) == ["09:00", "12:00"])
        #expect(occurrences.map(\.state) == [.open, .done])
        #expect(occurrences.last?.completions.count == 2)
    }

    /// The app has a fixed date for the ECG now, so the other scheduler says nothing about a trigger. It doesn't matter that both are imported together.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatHasAFixedDateNow() throws {
        let triggers = TaskSchedule.Start.after([.init(task: "first", days: 1), .init(task: "ecg", days: 1)])
        var device = try Self.device([
            ("2027-01-01", .once(at: "12:00", starting: triggers)),
            ("2027-01-11", .once(on: "2027-01-12", at: "12:00"))
        ])
        try device.load([
            try Device.completion("a", of: "first", due: 9, on: 8),
            try Device.completion("b", due: 9, on: 9),
            try Device.completion("c", due: 10, on: 10)
        ])
        #expect(device.occurrences == ["ecg 9 done", "first 9 done", "ecg 10 done", "ecg 12 open"])
    }

    /// The device is further west than before, so the old times are other ones here. The trigger still leads to the right occurrence.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatHasAFixedDateNowInAnotherTimeZone() throws {
        var device = try Self.device([
            ("2027-01-01", .once(at: "12:00", starting: .after("first", days: 1))),
            ("2027-01-11", .once(on: "2027-01-11", at: "12:00"))
        ])
        let timeZone = try #require(TimeZone(secondsFromGMT: -3 * 3600))
        try device.load([
            try Device.completion("a", of: "first", due: 9, on: 9, time: "09:00", timeZone: timeZone),
            try Device.completion("b", due: 10, on: 10, after: 9, time: "09:00", timeZone: timeZone)
        ])
        #expect(device.occurrences == ["first 9 done", "ecg 10 done", "ecg 11 open"])
        #expect(device.state.occurrences(in: "2027-01-10"..."2027-01-10").map(\.time) == ["12:00"])
    }

    /// In the new scheduler, the first ECG led to nothing, because the task got a fixed date before that. This one has nothing to do with the old ECG.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func triggerThatLeadsNowhere(isKnown: Bool) throws {
        var device = try Self.device([
            ("2027-01-01", .once(at: "12:00", starting: .after("first", days: 5))),
            ("2027-01-11", .once(on: "2027-01-14", at: "12:00"))
        ])
        let first = try Device.completion("a", of: "first", due: 9, on: 9)
        try device.load((isKnown ? [first] : []) + [try Device.completion("b", due: 10, on: 10, after: 9)])
        #expect(device.occurrences == ["first 9 \(isKnown ? "done" : "open")", "ecg 10 done", "ecg 14 open"])
    }

    /// The user skipped the ECG at noon, and did another one in the evening, which the new scheduler has too.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func repeatingEventNextToAFixedDate() throws {
        var device = try Self.device([
            ("2027-01-01", .once(at: "18:00", starting: .after("first", days: 0))),
            ("2027-01-09", .once(on: "2027-01-09", at: "18:00"))
        ])
        try device.load([
            try Device.completion("a", due: 9, on: 9, reason: "No watch"),
            try Device.completion("b", of: "first", due: 9, on: 9),
            try Device.completion("c", due: 9, on: 10, after: 9, time: "18:00")
        ])
        let occurrences = device.state.occurrences(in: "2027-01-09"..."2027-01-09").filter { $0.id.task.value == "ecg" }
        #expect(occurrences.map(\.time) == ["12:00", "18:00"])
        #expect(occurrences.map(\.state) == [.skipped, .done])
    }

    /// The study had moved a fixed date on the same day. The completion of the occurrence that is stored has priority over the one that only fits nearly.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func fixedDatesOnOneDay() throws {
        var device = try Self.device([
            ("2027-01-01", .once(on: "2027-01-08", at: "12:00")),
            ("2027-01-10", .once(at: "12:00", starting: .after("first", days: 5)))
        ])
        let skipped = try Device.completion("a", due: 8, on: 7, after: 1, reason: "No watch", time: "09:00")
        try device.load([skipped, try Device.completion("b", due: 8, on: 8, after: 2)])
        let occurrences = device.state.occurrences(in: "2027-01-08"..."2027-01-08")
        #expect(occurrences.map(\.time) == ["09:00", "12:00"])
        #expect(occurrences.map(\.state) == [.skipped, .done])
    }

    /// The new scheduler had a fixed date for the last of these events. The one before keeps its own day.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func seriesThatEndsWithAFixedDate() throws {
        let triggers = TaskSchedule.Start.after([.init(task: "first", days: 1), .init(task: "ecg", days: 1)])
        var device = try Self.device([("2027-01-01", .once(at: "12:00", starting: triggers)), ("2027-01-08", .once(on: "2027-01-10", at: "12:00"))])
        try device.load([
            try Device.completion("a", of: "first", due: 9, on: 8),
            try Device.completion("b", due: 9, on: 9, after: 8),
            try Device.completion("c", due: 10, on: 10, after: 9)
        ])
        #expect(device.occurrences == ["ecg 9 done", "first 9 done", "ecg 10 done"])
    }

    /// The user did something else right after they skipped a fixed date. It can't be the reason why that was created.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func triggerIsNeverLaterThanTheEvent() throws {
        var device = try Self.device([
            ("2027-01-01", .once(on: "2027-01-09", at: "12:00")),
            ("2027-01-10", .once(at: "12:00", starting: .after("first", days: 5)))
        ])
        let skipped = try Device.completion("a", due: 9, on: 9, after: 9, reason: "No watch", createdEarlier: 30)
        try device.load([skipped, try Device.completion("b", of: "first", due: 9, on: 9)])
        #expect(device.occurrences == ["ecg 9 skipped", "first 9 done", "ecg 14 open"])
    }

    /// The user skipped the daily ECG in the morning. Then it became a follow-up on the same day, which they did on the next one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUpOnTheDayOfARepeatingEvent() throws {
        var device = try Self.device([("2027-01-09", .once(at: "18:00", starting: .after("first", days: 0)))])
        try device.load([
            try Device.completion("a", due: 9, on: 9, reason: "No watch"),
            try Device.completion("b", of: "first", due: 9, on: 9),
            try Device.completion("c", due: 9, on: 10, after: 9)
        ])
        let occurrences = device.state.occurrences(in: "2027-01-09"..."2027-01-09").filter { $0.id.task.value == "ecg" }
        #expect(occurrences.map(\.time) == ["12:00", "18:00"])
        #expect(occurrences.map(\.state) == [.skipped, .done])
    }

    /// Something at another time was imported for the same version and day. The follow-up is the one at the time of the version.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 0..<8)
    func followUpNextToAnotherOccurrence(number: Int) throws {
        var device = try Self.device([("2027-01-01", .once(at: "14:00", starting: .after("first", days: 5)))])
        let first = try Device.completion("a", of: "first", due: 9, on: 9)
        // The order of the stored resources depends on their ids.
        try device.load([
            first, try Device.completion("x\(number)", due: 14, on: 14), try Device.completion("y\(number)", due: 14, on: 14, after: 9, reason: "No watch")
        ])
        for changes in try Self.changes(.daily(at: "09:00"), on: "2027-01-14", revision: 1, in: device) {
            try device.store.apply(changes)
        }
        try device.load([first, try Device.completion("c", due: 14, on: 15, after: 9)])
        let occurrences = device.state.occurrences(in: "2027-01-14"..."2027-01-14")
        #expect(occurrences.map(\.time) == ["09:00", "12:00", "14:00"])
        #expect(occurrences.map(\.completions.count) == [0, 1, 1])
    }

    /// The task repeated when the user skipped it for the first time. Two follow-ups with the same day as their trigger must not be mixed up.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatRepeatedOnTheFirstDay() throws {
        let triggers = TaskSchedule.Start.after([.init(task: "first", days: 1), .init(task: "ecg", days: 1)])
        var device = try Self.device([("2027-01-09", .once(at: "12:00", starting: triggers))])
        try device.load([
            try Device.completion("a", due: 9, on: 9, reason: "No watch"),
            try Device.completion("b", of: "first", due: 9, on: 9),
            try Device.completion("c", due: 10, on: 10, after: 9)
        ])
        #expect(device.occurrences == ["ecg 9 skipped", "first 9 done", "ecg 10 done", "ecg 11 open"])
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
        let first = try Device.completion("a", of: "first", due: 2, on: 2)
        try device.load([first])
        try device.load([first, try Device.completion("b", due: 7, on: 7, after: 2, timeZone: auckland)])
        #expect(device.occurrences == ["first 2 done", "ecg 7 done", "ecg 13 open"])
    }
}
