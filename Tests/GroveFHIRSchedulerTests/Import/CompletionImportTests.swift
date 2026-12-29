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


/// Tests "Converting a completion" in `docs/fhir-scheduler/migration.md`.
@Suite
struct CompletionImportTests {
    /// A user with one task, whose completions are imported on 10 January 2027.
    @available(iOS 18, macOS 15, watchOS 11, *)
    struct Device {
        static let task = TaskIdentifier(system: "https://example.org/my-app/tasks", value: "bp")
        static let today: LocalDate = "2027-01-10"

        var store = ResourceStore()

        var state: SchedulerState {
            SchedulerState(store.snapshot(generation: 0), subject: "Patient/x")
        }

        /// The done occurrences, in the form "01-05 09:00".
        var done: [String] {
            state.occurrences(in: "2026-01-01"..."2028-01-01").filter { $0.state == .done }.flatMap { occurrence in
                occurrence.completions.map { _ in "\(occurrence.date) \(occurrence.time?.description.prefix(5) ?? "all day")".dropFirst(5) }.map(String.init)
            }
        }

        /// Registers a task that the user already had since 1 January 2027.
        init(_ schedule: TaskSchedule, revision: Int = 1) throws {
            try register(schedule, revision: revision)
        }

        /// A completion with the id "a", "b" or similar, in the form "2027-01-05 09:00".
        static func completion(_ id: String, _ text: String, of task: String = "bp") throws -> EarlierCompletion {
            let parts = text.split(separator: " ")
            let date = try #require(LocalDate(String(parts[0])))
            let time = parts.count > 1 ? LocalTime(String(parts[1])) : nil
            let start = TimeZone.gmt.date(of: date, at: time ?? .midnight)
            return EarlierCompletion(
                id: id,
                task: task,
                date: date,
                time: time,
                completedAt: start.addingTimeInterval(60),
                timeZone: .gmt,
                origin: EarlierCompletion.Origin(task: "old", effectiveFrom: Date(timeIntervalSince1970: 1_700_000_000.5), start: start)
            )
        }

        static func completions(_ texts: [String]) throws -> [EarlierCompletion] {
            try zip("abcdefgh", texts).map { try completion(String($0), $1) }
        }

        mutating func register(_ schedule: TaskSchedule, revision: Int, firstDay: LocalDate? = "2027-01-01", today: LocalDate = today) throws {
            let planner = RegistrationPlanner(
                subject: "Patient/x",
                identifierSystem: Self.task.system,
                today: today,
                now: try ExchangeInstant.fhirDateTime(Self.today.noon.addingTimeInterval(TimeInterval(revision)))
            )
            let definition = TaskDefinition(id: Self.task.value, title: "\(revision)", schedule: schedule, firstDay: firstDay)
            let revision = FHIRScheduler.TaskSetRevision(set: "https://example.org/my-app/task-sets/main", run: 1, revision: revision)
            for changes in planner.plan(registering: [definition], as: revision, in: state).units {
                try store.apply(changes)
            }
        }

        func resources(_ completions: [EarlierCompletion]) throws -> [ModelsR4.Task] {
            let planner = CompletionImport(
                subject: "Patient/x",
                identifierSystem: Self.task.system,
                today: Self.today,
                now: try ExchangeInstant.fhirDateTime(Self.today.noon)
            )
            return planner.resources(for: completions, in: state)
        }

        @discardableResult
        mutating func load(_ completions: [EarlierCompletion]) throws -> Int {
            let resources = try resources(completions)
            try store.apply(resources.map { .complete($0) })
            return resources.count
        }

        mutating func undo(_ id: String) throws {
            try store.apply([.undo(task: id, at: try ExchangeInstant.fhirDateTime(Self.today.noon.addingTimeInterval(60)))])
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    struct Example: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let schedule: TaskSchedule
        let completions: [String]
        let done: [String]

        init(_ description: String, _ schedule: TaskSchedule, _ completions: [String], _ done: [String]) {
            self.testDescription = description
            self.schedule = schedule
            self.completions = completions
            self.done = done
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    static var examples: [Example] {
        let twice = TaskSchedule.daily(at: "08:00", "20:00")
        let start = TaskSchedule.Start.on("2027-01-01")
        return [
            Example("same date and time", .daily(at: "09:00"), ["2027-01-05 09:00", "2027-01-06 09:00"], ["01-05 09:00", "01-06 09:00"]),
            Example("the time has moved", .daily(at: "09:00"), ["2027-01-05 06:00"], ["01-05 09:00"]),
            Example("the time has moved by a few seconds", .daily(at: "09:00"), ["2027-01-05 09:00:03"], ["01-05 09:00"]),
            Example("the nearest time", twice, ["2027-01-05 21:00", "2027-01-05 07:00"], ["01-05 08:00", "01-05 20:00"]),
            Example("the nearest time is taken", twice, ["2027-01-05 07:00", "2027-01-05 09:00"], ["01-05 08:00", "01-05 20:00"]),
            Example("the earlier one of two equally near times", .daily(at: "08:00", "10:00"), ["2027-01-05 09:00"], ["01-05 08:00"]),
            Example("an exact match comes first", .daily(at: "08:00", "09:00"), ["2027-01-05 07:50", "2027-01-05 08:00"], ["01-05 08:00", "01-05 09:00"]),
            Example("more completions than times", .daily(at: "09:00"), ["2027-01-05 06:00", "2027-01-05 07:00"], ["01-05 07:00", "01-05 09:00"]),
            Example("the same event twice", .daily(at: "09:00"), ["2027-01-05 09:00", "2027-01-05 09:00"], ["01-05 09:00", "01-05 09:00"]),
            Example("the whole day now", .daily(), ["2027-01-05 14:00"], ["01-05 all day"]),
            Example("the whole day before", .daily(at: "09:00"), ["2027-01-05"], ["01-05 09:00"]),
            Example("not due on that date", .daily(every: 2, at: "09:00", starting: start), ["2027-01-04 09:00"], ["01-04 09:00"]),
            Example("before the first day", .daily(at: "09:00"), ["2026-12-30 09:00", "2026-12-31"], ["12-30 09:00", "12-31 all day"]),
            Example("once, on the same day", .once(on: "2027-01-05"), ["2027-01-05 14:37"], ["01-05 all day"]),
            Example("once, moved to a day that is over", .once(on: "2027-01-08"), ["2027-01-02 09:00"], ["01-08 all day"]),
            Example("once, moved to today", .once(on: "2027-01-10"), ["2027-01-02 09:00"], ["01-02 09:00"]),
            Example("once, moved to the future", .once(on: "2027-01-12"), ["2027-01-02 09:00"], ["01-02 09:00"]),
            Example("once, one day off because of the time zone", .once(on: "2027-01-11"), ["2027-01-10 23:30"], ["01-11 all day"]),
            Example("once, done twice", .once(on: "2027-01-08"), ["2027-01-05 09:00", "2027-01-02 09:00"], ["01-05 09:00", "01-08 all day"])
        ]
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: examples)
    func occurrence(_ example: Example) throws {
        var device = try Device(example.schedule)
        let completions = try Device.completions(example.completions)
        #expect(try device.load(completions) == completions.count)
        #expect(device.done == example.done)
        #expect(try device.load(completions) == 0)
        #expect(device.done == example.done)
        #expect(device.state.unsupported.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func interruptedImportGivesTheSameResult() throws {
        let completions = try Device.completions(["2027-01-05 07:50", "2027-01-05 08:00", "2027-01-05 08:10", "2027-01-06 12:00", "2027-01-06 08:00"])
        var device = try Device(.daily(at: "08:00", "09:00", "10:00"))
        let resources = try device.resources(completions)
        for count in 0...resources.count {
            var interrupted = device
            try interrupted.store.apply(resources.prefix(count).map { .complete($0) })
            #expect(try interrupted.load(completions) == resources.count - count)
            #expect(interrupted.done == ["01-05 08:00", "01-05 09:00", "01-05 10:00", "01-06 08:00", "01-06 10:00"])
        }
        try device.load(completions)
        #expect(device.done == ["01-05 08:00", "01-05 09:00", "01-05 10:00", "01-06 08:00", "01-06 10:00"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func laterCompletionsDoNotTakeAnOccurrenceTwice() throws {
        var device = try Device(.daily(at: "08:00", "20:00"))
        try device.load([try Device.completion("a", "2027-01-05 07:00")])
        try device.load([try Device.completion("a", "2027-01-05 07:00"), try Device.completion("b", "2027-01-05 07:30")])
        #expect(device.done == ["01-05 08:00", "01-05 20:00"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func undoneCompletionIsNotImportedAgain() throws {
        var device = try Device(.daily(at: "09:00"))
        let completions = try Device.completions(["2027-01-05 08:00"])
        try device.load(completions)
        try device.undo("a")
        #expect(try device.load(completions) == 0)
        #expect(device.done.isEmpty)
        // Its occurrence is free again.
        #expect(try device.load(completions + [try Device.completion("b", "2027-01-05 07:00")]) == 1)
        #expect(device.done == ["01-05 09:00"])
    }

    /// An app that is out of date has stored a version after the newer one, and hasn't cleaned it up.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionNeverPointsToALateVersion() throws {
        var device = try Device(.daily(at: "09:00"))
        let late = device
        device = try Device(.daily(at: "09:00", ending: .on("2027-01-20")), revision: 2)
        for version in late.store.snapshot(generation: 0).serviceRequests {
            try device.store.apply([.create(version)])
        }
        let versions = try #require(device.state.histories[Device.task]?.versions)
        #expect(versions.map(\.registration?.revision).sorted { ($0 ?? 0) < ($1 ?? 0) } == [1, 2])
        let resource = try #require(try device.resources(try Device.completions(["2026-12-01 09:00"])).first)
        #expect(resource.focus?.serviceRequestID == versions.first { $0.registration?.revision == 2 }?.id)
    }

    /// Only a task that is still due once takes completions from other days.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatWasDueOnceAndRepeatsNow() throws {
        var device = try Device(.once(on: "2027-01-07", at: "09:00"))
        try device.register(.daily(at: "09:00", starting: .on("2027-01-01")), revision: 2, today: "2027-01-05")
        try device.load(try Device.completions(["2027-01-09 08:00", "2027-01-09 20:00"]))
        #expect(device.done == ["01-09 09:00", "01-09 20:00"])
    }

    /// The origin is only information, so it never keeps a completion from being imported.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func originThatFHIRCannotExpress() throws {
        let device = try Device(.daily(at: "09:00"))
        let completion = EarlierCompletion(
            id: "a",
            task: "bp",
            date: "2027-01-05",
            time: "09:00",
            completedAt: Device.today.noon,
            timeZone: .gmt,
            origin: EarlierCompletion.Origin(task: "", effectiveFrom: .distantPast, start: .distantPast)
        )
        let resource = try #require(try device.resources([completion]).first)
        #expect(resource.extension?.count == 1)
    }

    /// The first version can begin at a date that FHIR can't express. It is still known then that something was imported for its event.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func eventOfAVersionThatFHIRCannotExpressIsNotRestored(isUndone: Bool) throws {
        func completion(_ id: String, start: Date = Device.today.noon, restoredFrom: [Date]) -> EarlierCompletion {
            EarlierCompletion(
                id: id,
                task: "bp",
                date: "2027-01-05",
                time: "09:00",
                completedAt: Device.today.noon,
                timeZone: .gmt,
                origin: EarlierCompletion.Origin(task: "old", effectiveFrom: .distantPast, start: start, restoredFrom: restoredFrom)
            )
        }
        var device = try Device(.once(on: "2027-01-05", at: "09:00"))
        #expect(try device.load([completion("a", restoredFrom: [])]) == 1)
        if isUndone {
            try device.undo("a")
        }
        #expect(try device.resources([completion("b", restoredFrom: [.distantPast])]).isEmpty)
        #expect(try device.resources([completion("b", restoredFrom: [Device.today.noon])]).count == 1)
        // On another device, a version with the same id can be about another event.
        #expect(try device.resources([completion("b", start: Device.today.noon.addingTimeInterval(86_400), restoredFrom: [.distantPast])]).count == 1)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionsOfUnknownTasksAreLeftOut() throws {
        let device = try Device(.daily())
        #expect(try device.resources([try Device.completion("a", "2027-01-05", of: "other")]).isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resource() throws {
        var device = try Device(.daily(at: "09:00"))
        var completion = try Device.completion("6f8a3c1e-0000-4000-8000-000000000001", "2027-01-05 06:00")
        completion = EarlierCompletion(
            id: completion.id,
            task: completion.task,
            date: completion.date,
            time: completion.time,
            completedAt: completion.completedAt,
            timeZone: try #require(TimeZone(identifier: "Asia/Kolkata")),
            origin: completion.origin
        )
        try device.load([completion])
        let task = try #require(device.state.occurrences(in: "2027-01-05"..."2027-01-05").first?.completions.first?.resource)
        let json = try LosslessJSONValue(parsing: JSONEncoder().encode(task))
        let versionID = try #require(device.state.histories[Device.task]?.versions.first?.id)
        let expected = """
        {
            "resourceType": "Task", "id": "6f8a3c1e-0000-4000-8000-000000000001", "status": "completed", "intent": "order",
            "authoredOn": "2027-01-10T12:00:00Z", "lastModified": "2027-01-10T12:00:00Z",
            "executionPeriod": { "end": "2027-01-05T11:31:00+05:30" },
            "for": { "reference": "Patient/x" },
            "focus": {
                "reference": "ServiceRequest/\(versionID)",
                "identifier": { "system": "https://example.org/my-app/tasks", "value": "bp" }
            },
            "extension": [
                {
                    "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-occurrence",
                    "extension": [{ "url": "date", "valueDate": "2027-01-05" }, { "url": "time", "valueTime": "09:00:00" }]
                },
                {
                    "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-migrated-from",
                    "extension": [
                        { "url": "task", "valueString": "old" },
                        { "url": "effectiveFrom", "valueDateTime": "2023-11-15T03:43:20.5+05:30" },
                        { "url": "start", "valueDateTime": "2027-01-05T11:30:00+05:30" }
                    ]
                }
            ]
        }
        """
        let expectedJSON = try LosslessJSONValue(parsing: Data(expected.utf8))
        #expect(String(decoding: json.canonicalBytes(), as: UTF8.self) == String(decoding: expectedJSON.canonicalBytes(), as: UTF8.self))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionPointsToTheVersionThatAppliesOnItsDate() throws {
        var device = try Device(.daily(at: "09:00"))
        // Another device has changed the task on the same day, so the old version has ended.
        try device.register(.daily(at: "12:00"), revision: 2)
        let versions = try #require(device.state.histories[Device.task]?.versions).sorted { $1.wasWritten(after: $0) }
        #expect(versions.map(\.period?.lastDay) == ["2027-01-09", nil])
        let resources = try device.resources(try Device.completions(["2026-12-31 09:00", "2027-01-05 09:00", "2027-01-10 12:00"]))
        let focus = Dictionary(uniqueKeysWithValues: resources.map { ($0.id?.value?.string, $0.focus?.serviceRequestID) })
        // No version applies on the first date, so it is the latest one.
        #expect(focus == ["a": versions[1].id, "b": versions[0].id, "c": versions[1].id])
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalDate {
    fileprivate var noon: Date {
        TimeZone.gmt.date(of: self, at: "12:00")
    }
}
