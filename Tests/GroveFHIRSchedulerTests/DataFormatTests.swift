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
import GroveLocalization
import ModelsR4
import Testing


/// Checks the resources against `docs/fhir-scheduler/data-format.md`.
@Suite
struct DataFormatTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let set = "https://example.org/my-app/task-sets/main"
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let task = TaskIdentifier(system: "https://example.org/my-app/tasks", value: "bp-weekly")

    @available(iOS 18, macOS 15, watchOS 11, *)
    static let schedules: [TaskSchedule] = [
        .once(on: "2027-01-04"),
        .once(on: "2027-01-04", at: "14:00", lasting: .minutes(30)),
        .daily(starting: .on("2027-01-04")),
        .daily(every: 3, at: "08:00", "20:00:30", lasting: .hours(2), starting: .on("2027-01-04"), ending: .on("2027-05-04")),
        .weekly(starting: .on("2027-01-04")),
        .weekly(every: 2, on: .sunday, .monday, .wednesday, at: "09:00", "10:00", lasting: .seconds(90), starting: .on("2027-01-04")),
        .monthly(every: 2, starting: .on("2027-01-31")),
        .monthly(onDay: 31, at: "09:00", lasting: .milliseconds(1500), starting: .on("2027-01-04")),
        .yearly(every: TaskSchedule.largestInterval, starting: .on("2028-02-29"))
    ]

    /// The JSON examples of the document.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func example(_ name: String) throws -> LosslessJSONValue {
        let url = try #require(Bundle.module.url(forResource: "data-format-examples", withExtension: "json"))
        return try #require(try LosslessJSONValue(parsing: Data(contentsOf: url))[name])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func decode<Resource: Decodable>(_ json: LosslessJSONValue) throws -> Resource {
        try JSONDecoder().decode(Resource.self, from: json.canonicalBytes())
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func expectUnsupported(_ json: LosslessJSONValue, _ comment: Comment? = nil) throws {
        var store = ResourceStore()
        store.load(json)
        let state = SchedulerState(store.snapshot(generation: 0))
        #expect(state.unsupported.count == 1, comment)
        #expect(state.occurrences(in: "2026-01-01"..."2027-12-31").isEmpty, comment)
    }

    /// Stores a task as the planner does it, and reads it again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func store(_ definition: TaskDefinition) throws -> (json: LosslessJSONValue, userInfo: TaskDefinition.UserInfo) {
        let planner = RegistrationPlanner(
            subject: "Patient/example",
            identifierSystem: task.system,
            today: "2026-01-05",
            now: DateTime("2026-01-05T08:12:40+01:00")
        )
        try definition.validate()
        let plan = planner.plan(registering: [definition], as: FHIRScheduler.TaskSetRevision(set: set, run: 1, revision: 1), in: SchedulerState())
        var store = ResourceStore()
        try store.apply(#require(plan.units.first))
        let snapshot = store.snapshot(generation: 0)
        let version = try #require(snapshot.serviceRequests.first)
        return (try #require(store.json(of: "ServiceRequest/" + (version.id?.value?.string ?? ""))), try TaskVersion(version).userInfo)
    }

    // MARK: The examples of the document

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func readsTheExampleOfAVersion() throws {
        let version = try TaskVersion(Self.decode(Self.example("version")))
        #expect(version.id == "f664c2e68b2f4e8268596cbe946dc371")
        #expect(version.task == Self.task)
        #expect(version.title == TaskDefinition.Text("Measure your blood pressure", translations: ["de": "Blutdruck messen"]))
        #expect(version.instructions == "Sit down and rest for five minutes first.")
        #expect(version.category == .measurement)
        #expect(version.completionPolicy == .sameDay)
        #expect(version.reminder == .atStart)
        #expect(version.schedule == .weekly(every: 2, on: .monday, at: "09:00", starting: .on("2026-01-05")))
        #expect(version.firstDay == "2026-01-05")
        #expect(version.lastDay == nil)
    }

    /// The planner writes exactly the resource that the document shows, including the derived id.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func writesTheExampleOfAVersion() throws {
        let definition = TaskDefinition(
            id: "bp-weekly",
            title: TaskDefinition.Text("Measure your blood pressure", translations: ["de": "Blutdruck messen"]),
            instructions: "Sit down and rest for five minutes first.",
            category: .measurement,
            schedule: .weekly(every: 2, on: .monday, at: "09:00"),
            completionPolicy: .sameDay,
            reminder: .atStart
        )
        let planner = RegistrationPlanner(
            subject: "Patient/example",
            identifierSystem: Self.task.system,
            today: "2026-01-05",
            now: DateTime("2026-01-05T08:12:40+01:00")
        )
        let plan = planner.plan(registering: [definition], as: FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: 4), in: SchedulerState())
        var store = ResourceStore()
        for changes in plan.units {
            try store.apply(changes)
        }
        let example = try Self.example("version")
        #expect(store.count == 1)
        #expect(store.json(of: "ServiceRequest/" + (example["id"]?.text ?? "")) == example)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func writesTheExampleOfAReplacement() throws {
        var store = ResourceStore()
        store.load(try Self.example("version"))
        let planner = RegistrationPlanner(
            subject: "Patient/example",
            identifierSystem: Self.task.system,
            today: "2026-12-27",
            now: DateTime("2026-12-27T17:30:00+01:00"),
            change: "0b9f4b1e-6a52-4c0d-9e57-3f1d2c8a7b64"
        )
        let definition = TaskDefinition(
            id: "bp-weekly",
            title: "Measure your blood pressure twice",
            schedule: .weekly(every: 2, on: .monday, at: "09:00"),
            completionPolicy: .anytime
        )
        let plan = planner.plan(
            registering: [definition],
            as: FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: 5),
            in: SchedulerState(store.snapshot(generation: 0))
        )
        #expect(plan.units.count == 1)
        for changes in plan.units {
            try store.apply(changes)
        }
        // The old version differs from the first example only in the fields that the second one lists.
        var ended = try Self.example("version")
        let changedFields = try Self.example("ended")
        ended["status"] = changedFields["status"]
        ended["extension"] = .array((ended["extension"]?.elements ?? []) + (changedFields["extension"]?.elements ?? []))
        ended["occurrenceTiming"]?["repeat"]?["boundsPeriod"] = changedFields["occurrenceTiming"]?["repeat"]?["boundsPeriod"]
        #expect(store.json(of: "ServiceRequest/f664c2e68b2f4e8268596cbe946dc371") == ended)
        #expect(store.json(of: "ServiceRequest/83d93513611660dfa83da9af535c0cbd") == (try Self.example("nextVersion")))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func writesAndReadsTheExampleOfACompletion() throws {
        let occurrence = TaskOccurrence.ID(task: Self.task, date: "2027-01-04", time: "09:00")
        let resource = ModelsR4.Task(
            status: .completed,
            of: occurrence,
            id: "5f0c7a52-3c0e-4b0e-9d59-0a4b1f6f7f11",
            versionID: "83d93513611660dfa83da9af535c0cbd",
            subject: "Patient/example",
            at: DateTime("2027-01-04T09:12:05+01:00"),
            result: Reference(reference: "Observation/example-blood-pressure")
        )
        #expect(try LosslessJSONValue(encoding: resource) == Self.example("completion"))
        let record = try OccurrenceRecord(Self.decode(Self.example("completion")))
        #expect(record.occurrence == occurrence)
        #expect(record.versionID == "83d93513611660dfa83da9af535c0cbd")
        #expect(record.completion?.results.map { $0.reference?.value?.string } == ["Observation/example-blood-pressure"])
        #expect(record.completion?.completedAt == (try Date("2027-01-04T08:12:05Z", strategy: .iso8601)))
    }

    /// A skipped occurrence has the same fields as the completion in the document, but no output.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    @MainActor
    func writesASkippedOccurrence() async throws {
        let now = try Date("2027-01-04T08:12:05Z", strategy: .iso8601)
        let timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let backend = ControllableBackend("Patient/example")
        let environment = FHIRScheduler.Environment(now: { now }, timeZone: { timeZone })
        let scheduler = FHIRScheduler(identifierSystem: Self.task.system, backend: backend, environment: environment)
        try await scheduler.setTasks([TaskDefinition(id: Self.task.value, title: "Title", schedule: .daily(at: "09:00"))], of: .main, revision: 1)
        let occurrence = try #require(scheduler.occurrences(on: "2027-01-04").first)
        try await scheduler.skip(occurrence, reason: CodeableConcept(text: "No cuff"))
        guard case .skip(let resource) = await backend.saved.last?.first else {
            Issue.record("The skip isn't stored.")
            return
        }
        let id = try #require(resource.id?.value?.string)
        #expect(UUID(uuidString: id)?.uuidString.lowercased() == id)
        var expected = try Self.example("completion")
        expected["id"] = .string(id)
        expected["status"] = .string("cancelled")
        expected["statusReason"] = .object(["text": .string("No cuff")])
        expected["output"] = nil
        expected["focus"]?["reference"] = .string("ServiceRequest/\(occurrence.shownVersionID)")
        #expect(try LosslessJSONValue(encoding: resource) == expected)
    }

    // MARK: Schedules

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func everyScheduleIsReadAsItWasWritten() throws {
        for schedule in Self.schedules {
            let stored = StoredSchedule(
                rhythm: schedule.rhythm,
                times: schedule.times,
                duration: schedule.duration,
                statedStartDate: "2027-01-04",
                triggers: [],
                period: ActivePeriod(firstDay: "2027-01-04", lastDay: schedule.lastDay(startDate: "2027-01-04"))
            )
            let json = try LosslessJSONValue(encoding: Timing(stored))
            #expect(try StoredSchedule(Self.decode(json)) == stored, "\(json)")
        }
    }

    /// The example from "Relative schedules" in `docs/fhir-scheduler/occurrences.md`, with a second task that this one follows.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func writesAndReadsAScheduleThatFollowsOthers() throws {
        let system = "https://example.org/my-app/tasks"
        let stored = StoredSchedule(
            rhythm: .once,
            times: ["09:00"],
            duration: nil,
            statedStartDate: nil,
            triggers: [
                StoredSchedule.Trigger(task: TaskIdentifier(system: system, value: "walking-test"), days: 3),
                StoredSchedule.Trigger(task: TaskIdentifier(system: system, value: "running-test"), days: Int64(Int32.max))
            ],
            period: ActivePeriod(firstDay: "2027-01-05", lastDay: nil)
        )
        func trigger(_ task: String, _ days: String) -> String {
            """
            {
              "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-trigger",
              "extension": [
                { "url": "task", "valueIdentifier": { "system": "\(system)", "value": "\(task)" } },
                { "url": "days", "valueUnsignedInt": \(days) }
              ]
            }
            """
        }
        let expected = """
        {
          "repeat": {
            "extension": [\(trigger("walking-test", "3")), \(trigger("running-test", "2147483647"))],
            "boundsPeriod": { "start": "2027-01-05" },
            "count": 1,
            "timeOfDay": ["09:00:00"]
          }
        }
        """
        let json = try LosslessJSONValue(encoding: Timing(stored))
        #expect(try json == LosslessJSONValue(parsing: Data(expected.utf8)))
        #expect(try StoredSchedule(Self.decode(json)) == stored)
        #expect(stored.startDate == nil)
    }

    /// Compares with JSON that is written by hand, because reading and writing could contain the same mistake.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func writtenSchedules() throws {
        func json(_ schedule: TaskSchedule) throws -> LosslessJSONValue? {
            let stored = StoredSchedule(
                rhythm: schedule.rhythm,
                times: schedule.times,
                duration: schedule.duration,
                statedStartDate: nil,
                triggers: [],
                period: ActivePeriod(firstDay: "2027-01-04", lastDay: nil)
            )
            var json = try LosslessJSONValue(encoding: Timing(stored))["repeat"]
            json?["boundsPeriod"] = nil
            return json
        }
        let expected: [(TaskSchedule, String)] = [
            (.once(on: "2027-01-04", at: "14:00"), #"{"count": 1, "timeOfDay": ["14:00:00"]}"#),
            (.daily(every: 3), #"{"frequency": 1, "period": 3, "periodUnit": "d"}"#),
            (
                .weekly(every: 2, on: .sunday, .saturday, .friday, .thursday, .wednesday, .tuesday, .monday),
                #"{"frequency": 7, "period": 2, "periodUnit": "wk", "dayOfWeek": ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]}"#
            ),
            (.monthly(), #"{"frequency": 1, "period": 1, "periodUnit": "mo"}"#),
            (.yearly(), #"{"frequency": 1, "period": 1, "periodUnit": "a"}"#),
            (.daily(at: "09:00", lasting: .minutes(30)), #"{"frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 30, "durationUnit": "min"}"#),
            (.daily(at: "09:00", lasting: .hours(2)), #"{"frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 2, "durationUnit": "h"}"#),
            (.daily(at: "09:00", lasting: .minutes(90)), #"{"frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 90, "durationUnit": "min"}"#),
            (.daily(at: "09:00", lasting: .seconds(90)), #"{"frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 90, "durationUnit": "s"}"#),
            (.daily(at: "09:00", lasting: .milliseconds(500)), #"{"frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 0.5, "durationUnit": "s"}"#)
        ]
        for (schedule, text) in expected {
            #expect(try json(schedule) == LosslessJSONValue(parsing: Data(text.utf8)))
        }
        let categories = [TaskDefinition.Category.questionnaire, .measurement, .medication, .article, .walkingTest, .runningTest]
        #expect(categories.map(\.code) == ["questionnaire", "measurement", "medication", "article", "walking-test", "running-test"])
    }

    /// FHIRModels writes the seconds of a time that wasn't read from text with the digits of the device's region, for example in Arabic.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func timesDoNotDependOnTheRegion() {
        #expect(FHIRTime("09:00" as LocalTime).originalSecondsString == "00")
        #expect(FHIRTime("23:59:59" as LocalTime).description == "23:59:59")
    }

    /// A third of an hour has endless digits. The whole seconds have to be right anyway.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [("0.3333333333333333333333333333", 1199.999), ("0.5", 1800), ("0.99999999999999999999999", 3599.999)])
    func durationWithManyDigits(value: String, seconds: Double) throws {
        var json = try Self.example("version")
        json["occurrenceTiming"]?["repeat"]?["duration"] = .number(value)
        json["occurrenceTiming"]?["repeat"]?["durationUnit"] = .string("h")
        let duration = try #require(try TaskVersion(Self.decode(json)).schedule.duration)
        #expect(abs(duration / .seconds(1) - seconds) < 0.002)
    }

    /// Everything that "Supported schedules" doesn't list makes a schedule unsupported.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        #""frequency": 1, "period": 1"#,
        #""frequency": 1, "periodUnit": "d""#,
        #""period": 1, "periodUnit": "d""#,
        #""frequency": 2, "period": 1, "periodUnit": "d""#,
        #""frequency": 1, "period": 1.5, "periodUnit": "d""#,
        #""frequency": 1, "period": 0, "periodUnit": "d""#,
        #""frequency": 1, "period": -1, "periodUnit": "d""#,
        #""frequency": 1, "period": 2147483648, "periodUnit": "d""#,
        #""frequency": 1, "period": 6, "periodUnit": "h""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "periodMax": 2"#,
        #""frequency": 1, "frequencyMax": 2, "period": 1, "periodUnit": "d""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "count": 5"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "dayOfWeek": ["mon"]"#,
        #""frequency": 1, "period": 1, "periodUnit": "mo", "dayOfWeek": ["mon"]"#,
        #""frequency": 2, "period": 1, "periodUnit": "wk", "dayOfWeek": ["mon", "mon"]"#,
        #""frequency": 1, "period": 1, "periodUnit": "wk", "dayOfWeek": ["mon", "tue"]"#,
        #""frequency": 2, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00", "09:00:00"]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00.5"]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:60"]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "when": ["MORN"]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "offset": 5"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "duration": 5, "durationUnit": "min""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 0, "durationUnit": "min""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 5"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 1, "durationUnit": "d""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 5, "durationMax": 6, "durationUnit": "min""#,
        #""count": 2"#,
        #""count": 1, "countMax": 2"#,
        #""count": 1, "frequency": 1, "period": 1, "periodUnit": "d""#,
        #""count": 1, "extension": [{"url": "@day", "valuePositiveInt": 4}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "mo", "extension": [{"url": "@day", "valuePositiveInt": 0}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "mo", "extension": [{"url": "@day", "extension": [{"url": "x", "valueBoolean": true}]}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "_timeOfDay": [{"id": "x"}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "wk", "dayOfWeek": ["mon"], "_dayOfWeek": [{"id": "x"}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": -5, "durationUnit": "min""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 0.000999, "durationUnit": "s""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 1000000, "durationUnit": "h""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "timeOfDay": ["09:00:00"], "duration": 9e127, "durationUnit": "h""#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "skipHolidays": true"#,
        #""count": 1, "dayOfWeek": ["mon"]"#,
        #""count": 1, "timeOfDay": ["09:00:00", "10:00:00"]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "extension": [{"url": "@start"}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "extension": [{"url": "@start", "valueDate": "2027-01"}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "extension": [{"url": "@start", "valueDateTime": "2027-01-04"}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "extension": [{"url": "@start", "valueDate": "2027-01-04"}, {"url": "@start", "valueDate": "2027-01-05"}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "extension": [{"url": "@start", "valueDate": "2027-01-04", "_valueDate": {"id": "x"}}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "mo", "extension": [{"url": "@day", "valuePositiveInt": 32}]"#,
        #""count": 1, "extension": [{"url": "@trigger", "valueDate": "2027-01-04"}]"#,
        #""count": 1, "extension": [{"url": "@start", @parts}]"#,
        #""count": 1, "extension": [{"url": "@start", "valueDate": "2027-01-04"}, {"url": "@trigger", @parts}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "d", "extension": [{"url": "@trigger", @parts}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "wk", "extension": [{"url": "@day", "valuePositiveInt": 3}]"#,
        #""frequency": 1, "period": 1, "periodUnit": "mo", "extension": [{"url": "@day", "valuePositiveInt": 3}, {"url": "@day", "valuePositiveInt": 4}]"#
    ])
    func unsupportedSchedules(fields: String) throws {
        let fields = fields
            .replacing("@start", with: SchedulerFormat.root + "StructureDefinition/grove-scheduler-start")
            .replacing("@trigger", with: SchedulerFormat.root + "StructureDefinition/grove-scheduler-trigger")
            .replacing("@parts", with: #""extension": [{"url": "task", "valueIdentifier": {"system": "https://example.org/x", "value": "walk"}}, {"url": "days", "valueUnsignedInt": 3}]"#)
            .replacing("@day", with: "http://hl7.org/fhir/StructureDefinition/timing-dayOfMonth")
        var json = try Self.example("version")
        json["occurrenceTiming"] = try LosslessJSONValue(parsing: Data(#"{"repeat": {"boundsPeriod": {"start": "2027-01-04"}, \#(fields)}}"#.utf8))
        try Self.expectUnsupported(json)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        #"{"start": "2027-01-04T00:00:00+01:00"}"#,
        #"{"start": "2027-01-04", "end": "2027-02-04T00:00:00Z"}"#,
        #"{"start": "2027-01-04", "end": "2027-01-03"}"#,
        #"{"start": "2027-01-04", "end": "2027-02"}"#,
        #"{"end": "2027-01-04"}"#,
        #"{"start": "2027-01-04", "id": "x"}"#,
        #"{"start": "2027-01-04", "extension": [{"url": "https://example.org/x", "valueBoolean": true}]}"#,
        #"{"start": "2027-01-04", "_start": {"id": "x"}}"#,
        #"{"start": "2027-01-04", "end": "2027-02-04", "_end": {"id": "x"}}"#
    ])
    func unsupportedActivePeriods(period: String) throws {
        var json = try Self.example("version")
        json["occurrenceTiming"]?["repeat"]?["boundsPeriod"] = try LosslessJSONValue(parsing: Data(period.utf8))
        try Self.expectUnsupported(json)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        #"{"code": {"text": "BID"}, "repeat": @}"#,
        #"{"event": ["2027-01-04"], "repeat": @}"#,
        #"{"extension": [{"url": "https://example.org/x", "valueBoolean": true}], "repeat": @}"#,
        #"{"modifierExtension": [{"url": "https://example.org/x", "valueBoolean": true}], "repeat": @}"#,
        #"{"event": ["2027-01-04"]}"#
    ])
    func unsupportedTimings(timing: String) throws {
        let repetition = #"{"boundsPeriod": {"start": "2027-01-04"}, "frequency": 1, "period": 1, "periodUnit": "d"}"#
        var json = try Self.example("version")
        json["occurrenceTiming"] = try LosslessJSONValue(parsing: Data(#"{"repeat": \#(repetition)}"#.utf8))
        #expect(throws: Never.self) {
            try TaskVersion(Self.decode(json))
        }
        json["occurrenceTiming"] = try LosslessJSONValue(parsing: Data(timing.replacing("@", with: repetition).utf8))
        try Self.expectUnsupported(json)
    }

    // MARK: Other fields

    /// Every field that the document requires, and values that it doesn't allow.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unsupportedVersions() throws {
        let changes: [String: [String?]] = [
            "intent": [#""plan""#],
            "code": [
                nil, #"{"coding": [{"code": "x"}]}"#, #"{"text": ""}"#,
                #"{"text": "x", "_text": {"extension": [{"url": "@", "extension": [{"url": "lang", "valueCode": "de"}, {"url": "content", "valueString": ""}]}]}}"#,
                #"{"text": "x", "_text": {"extension": [{"url": "@", "extension": [{"url": "content", "valueString": "y"}]}]}}"#
            ],
            "patientInstruction": [#""""#],
            "category": [#"[{"coding": [{"system": "https://example.org/ä", "code": "x"}]}]"#],
            "identifier": [
                nil, "[]", #"[{"value": "x"}]"#, #"[{"system": "https://example.org"}]"#, #"[{"system": "https://example.org", "value": "ä"}]"#,
                #"[{"system": "https://example.org", "value": "a b"}]"#,
                #"[{"system": "https://example.org/a b", "value": "a"}]"#, #"[{"system": "https://example.org/ä", "value": "a"}]"#,
                #"[{"system": "https://example.org", "value": "a"}, {"system": "https://example.org", "value": "b"}]"#
            ],
            "authoredOn": [nil, #""2027-01-04""#],
            "subject": [#"{"display": "x"}"#],
            "doNotPerform": ["true"],
            "asNeededBoolean": ["false", "true"],
            "implicitRules": [#""https://example.org/rules""#],
            "modifierExtension": [#"[{"url": "https://example.org/x", "valueBoolean": true}]"#],
            "occurrenceTiming": [nil, "{}"],
            "id": [#""a_b""#, #""\#(String(repeating: "a", count: 65))""#]
        ]
        for (field, values) in changes {
            for value in values {
                var json = try Self.example("version")
                let translation = "http://hl7.org/fhir/StructureDefinition/translation"
                json[field] = try value.map { try LosslessJSONValue(parsing: Data($0.replacing("@", with: translation).utf8)) }
                try Self.expectUnsupported(json, "\(field): \(value ?? "missing")")
            }
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unsupportedExtensions() throws {
        let mark = #"{"url": "set", "valueUri": "urn:x"}, {"url": "run", "valuePositiveInt": 1}, {"url": "revision", "valueUnsignedInt": 1}"#
        let version = #"{"url": "version", "valueId": "a"}"#
        let extensions = [
            #"{"url": "@registration", "extension": [{"url": "run", "valuePositiveInt": 1}]}"#,
            #"{"url": "@ended-by", "extension": [{"url": "set", "valueUri": "https://example.org"}]}"#,
            #"{"url": "@completion-policy", "valueCode": "on-weekends"}"#,
            #"{"url": "@completion-policy", "valueString": "anytime"}"#,
            #"{"url": "@reminder", "valueTime": "09:00:00.5"}"#,
            #"{"url": "@reminder", "valueString": "09:00:00"}"#,
            #"{"url": "@reminder", "valueBoolean": false}"#,
            #"{"url": "@reminder", "valueBoolean": true}, {"url": "@reminder", "valueTime": "10:00:00"}"#,
            #"{"url": "@completion-policy", "valueCode": "during"}, {"url": "@completion-policy", "valueCode": "anytime"}"#,
            // Marks without a version or with two of them, and a mark that appears twice.
            #"{"url": "@registration", "extension": [\#(mark)]}"#,
            #"{"url": "@registration", "extension": [\#(mark), {"url": "version", "valueId": "a"}, {"url": "version", "valueId": "a"}]}"#,
            #"{"url": "@registration", "extension": [\#(mark), \#(version)]}, {"url": "@registration", "extension": [\#(mark), \#(version)]}"#,
            // A mark without a revision, with a set that needs escaping, and one that ends a revision that can't be read.
            #"{"url": "@registration", "extension": [{"url": "set", "valueUri": "urn:x"}, {"url": "run", "valuePositiveInt": 1}, {"url": "version", "valueId": "a"}]}"#,
            #"{"url": "@ended-by", "extension": [{"url": "set", "valueUri": "urn:ä"}, {"url": "run", "valuePositiveInt": 1}]}"#,
            #"{"url": "@ended-by", "extension": [{"url": "set", "valueUri": "urn:x"}, {"url": "run", "valuePositiveInt": 1}, {"url": "revision", "valueString": "1"}]}"#
        ]
        for text in extensions {
            var json = try Self.example("version")
            let url = SchedulerFormat.root + "StructureDefinition/grove-scheduler-"
            json["extension"] = try LosslessJSONValue(parsing: Data("[\(text.replacing("@", with: url))]".utf8))
            try Self.expectUnsupported(json, "\(text)")
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func registrationMarkOnlyCountsForItsOwnVersion() throws {
        var json = try Self.example("version")
        #expect(StoredVersion(try Self.decode(json))?.registration == FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: 4))
        json["id"] = .string("copy")
        #expect(StoredVersion(try Self.decode(json))?.registration == nil)
        #expect(StoredVersion(try Self.decode(json))?.supported != nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unsupportedCompletions() throws {
        let changes: [String: [String?]] = [
            "id": [nil],
            "status": [#""in-progress""#],
            "intent": [#""plan""#],
            "focus": [
                nil, #"{"reference": "ServiceRequest/x"}"#, #"{"identifier": {"system": "https://example.org", "value": "x"}}"#,
                #"{"reference": "Patient/x", "identifier": {"system": "https://example.org", "value": "x"}}"#,
                #"{"reference": "ServiceRequest/x", "identifier": {"system": "https://example.org", "value": "a b"}}"#,
                #"{"reference": "ServiceRequest/x", "identifier": {"system": "https://example.org/ä", "value": "x"}}"#
            ],
            "for": [nil],
            "executionPeriod": [nil, #"{"start": "2027-01-04T09:12:05+01:00"}"#, #"{"end": "2027-01-04"}"#],
            "authoredOn": [nil, #""2027-01-04""#],
            "lastModified": [nil, #""2027-01-04""#, #""2027-01-04T09:12:04+01:00""#],
            "output": [#"[{"type": {"text": "x"}, "valueReference": {"reference": "x"}, "modifierExtension": [{"url": "https://example.org/x", "valueBoolean": true}]}]"#],
            "modifierExtension": [#"[{"url": "https://example.org/x", "valueBoolean": true}]"#],
            "implicitRules": [#""https://example.org/rules""#],
            "extension": [
                #"[{"url": "@"}]"#, #"[{"url": "@", "extension": [{"url": "date", "valueDate": "2027-01"}]}]"#,
                #"[{"url": "@", "extension": [{"url": "date", "valueDate": "2027-01-04"}, {"url": "time", "valueTime": "09:00:00.0"}]}]"#,
                #"[{"url": "@", "extension": [{"url": "date", "valueDate": "2027-01-04"}, {"url": "time", "valueString": "09:00:00"}]}]"#,
                #"[{"url": "@", "extension": [{"url": "date", "valueDate": "2027-01-04"}]}, {"url": "@", "extension": [{"url": "date", "valueDate": "2027-01-05"}]}]"#
            ]
        ]
        for (field, values) in changes {
            for value in values {
                var json = try Self.example("completion")
                json[field] = try value.map { try LosslessJSONValue(parsing: Data($0.replacing("@", with: SchedulerFormat.occurrenceURL).utf8)) }
                var store = ResourceStore()
                json["id"] = json["id"] ?? .string("")
                store.load(json)
                let state = SchedulerState(store.snapshot(generation: 0))
                #expect(state.unsupported.count == 1, "\(field): \(value ?? "missing")")
                #expect(state.histories.isEmpty)
            }
        }
    }

    /// The same names can mean something else in the other resource, or nothing at all.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func fieldsThatDoNotBelongToTheFormatAreIgnored() throws {
        let odd = #"{"system": "https://example.org/ä", "value": "x", "code": "x"}"#
        var completion = try Self.example("completion")
        completion["category"] = try LosslessJSONValue(parsing: Data(#"[{"coding": [\#(odd)]}]"#.utf8))
        completion["identifier"] = try LosslessJSONValue(parsing: Data("[\(odd)]".utf8))
        completion["occurrenceTiming"] = .object(["x": .string("y")])
        var version = try Self.example("version")
        version["focus"] = try LosslessJSONValue(parsing: Data(#"{"identifier": \#(odd)}"#.utf8))
        var store = ResourceStore()
        store.load(completion)
        store.load(version)
        let state = SchedulerState(store.snapshot(generation: 0))
        #expect(state.unsupported.isEmpty)
        #expect(state.occurrences(in: "2027-01-04"..."2027-01-04").map(\.state) == [.done])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        ("ServiceRequest/a", "a"), ("https://example.org/fhir/ServiceRequest/a", "a"), ("ServiceRequest/a/_history/3", "a"),
        ("ServiceRequest/ServiceRequest", "ServiceRequest"), ("https://example.org/ServiceRequest/ServiceRequest/_history/_history", nil),
        ("ServiceRequest/", nil), ("ServiceRequest", nil), ("Task/a", nil), ("ServiceRequest/a/b", nil), ("", nil),
        ("ServiceRequest/a/_history/", nil), ("ServiceRequest/a/_history", nil), ("ServiceRequest/a/x/3", nil), ("ServiceRequest/a_b", nil)
    ])
    func referenceToAVersion(text: String, id: String?) {
        #expect(Reference(reference: FHIRPrimitive(FHIRString(text))).serviceRequestID == id)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        ("2027-01-04T09:12:05+01:00", "2027-01-04T08:12:05Z"), ("2027-01-04T00:30:00-05:30", "2027-01-04T06:00:00Z"), ("2027-01-04T09:12:05Z", "2027-01-04T09:12:05Z"),
        // FHIRModels calculates another second if there are more than 17 digits.
        ("2027-01-04T09:12:59.00000000000000000Z", "2027-01-04T09:12:59Z"), ("2027-01-04T09:12:59.000999999999999999999Z", "2027-01-04T09:12:59Z")
    ])
    func pointInTime(text: String, expected: String) throws {
        #expect(try DateTime(text).pointInTime?.date == Date(expected, strategy: .iso8601))
        let withoutTime: DateTime = "2027-01-04"
        #expect(withoutTime.pointInTime == nil)
        for leapSecond in ["2016-12-31T23:59:60Z", "2016-12-31T23:59:60.000000000000000000Z"] {
            #expect(try DateTime(leapSecond).pointInTime == nil)
        }
    }

    /// Something else is stored where only the tasks should be. The app hears of it, and the tasks still work.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resourcesOfOtherTypesAreReported() throws {
        var store = ResourceStore()
        store.load(try Self.example("version"))
        store.load(try LosslessJSONValue(parsing: Data(#"{"resourceType": "Observation", "id": "a", "status": "final", "code": {"text": "x"}}"#.utf8)))
        // A server can take back a mistake.
        store.load(try LosslessJSONValue(parsing: Data(#"{"resourceType": "Observation", "id": "b", "status": "entered-in-error", "code": {"text": "x"}}"#.utf8)))
        let state = SchedulerState(store.snapshot(generation: 0))
        #expect(state.unsupported.map(\.reference) == ["Observation/a"])
        #expect(state.occurrences(in: "2026-01-05"..."2026-01-05").count == 1)
    }

    /// A server can add codes of its own, or a category that is only a text.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        (#"[{"coding": [{"code": "x"}, {"system": "urn:a"}, {"system": "urn:a", "code": "y"}, {"system": "urn:b", "code": "z"}]}]"#, "y"),
        (#"[{"text": "x"}, {"coding": [{"system": "urn:a", "code": "y"}]}, {"coding": [{"system": "urn:b", "code": "z"}]}]"#, "y"),
        (#"[{"text": "x"}, {"coding": [{"code": "x"}]}]"#, nil)
    ])
    func firstCompleteCategoryCounts(category: String, code: String?) throws {
        var json = try Self.example("version")
        json["category"] = try LosslessJSONValue(parsing: Data(category.utf8))
        #expect(try TaskVersion(Self.decode(json)).category == code.map { TaskDefinition.Category(system: "urn:a", code: $0) })
    }

    // MARK: Values of the app

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func valuesAreWrittenAsInTheDocument() throws {
        let definition = TaskDefinition(
            id: "bp",
            title: "Title",
            schedule: .daily(),
            completionPolicy: .anytime,
            userInfo: ["isUrgent": true, "dose": 2.5, "device": "cuff", "attempts": 3, "dosage-plan": .json(#"{"times": ["08:00"], "dose": 2.5}"#)]
        )
        let (json, userInfo) = try Self.store(definition)
        #expect(userInfo == definition.userInfo)
        let extensions = try #require(json["extension"]?.elements)
        // The first one is the registration mark.
        #expect(try .array(Array(extensions.dropFirst())) == #require(Self.example("values")["extension"]))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        "ä\n\t\"", " ", 0, -2_147_483_648, 2_147_483_647, false, 0.1, -0.001, 123_456_789_012_345.0, 1e-20, 2.0,
        .decimal(3), .decimal(Decimal(sign: .plus, exponent: 100, significand: 7))
    ] as [TaskDefinition.Value])
    func valueStaysTheSame(value: TaskDefinition.Value) throws {
        let definition = TaskDefinition(id: "bp", title: "Title", schedule: .daily(), userInfo: ["key": value])
        #expect(try Self.store(definition).userInfo == ["key": value])
    }

    /// A newer version of the app can know more kinds of values. They never change when a task is due, so the task still works.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unknownValuesAreLeftOut() throws {
        var (json, _) = try Self.store(TaskDefinition(id: "bp", title: "Title", schedule: .daily(), userInfo: ["known": 1]))
        func pair(_ parts: [String: LosslessJSONValue]...) -> LosslessJSONValue {
            .object([
                "url": .string("https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-value"),
                "extension": .array(parts.map { .object($0) })
            ])
        }
        let key: [String: LosslessJSONValue] = ["url": .string("key"), "valueString": .string("other")]
        json["extension"] = .array((json["extension"]?.elements ?? []) + [
            pair(key, ["url": .string("value"), "valueDate": .string("2027-01-05")]),
            pair(["url": .string("value"), "valueString": .string("no key")]),
            // If a key appears twice, the first one counts, also if it can't be read.
            pair(key, ["url": .string("value"), "valueString": .string("second")]),
            pair(["url": .string("key"), "valueString": .string("empty")]),
            pair(["url": .string("key"), "valueString": .string("known")], ["url": .string("value"), "valueInteger": .number("2")])
        ])
        // FHIR lets a field say only why it is empty. This is neither an empty text nor a zero.
        for (part, type) in [("value", "String"), ("value", "Integer"), ("value", "Decimal"), ("value", "Boolean"), ("json", "String")] {
            let empty = pair(["url": .string("key"), "valueString": .string(part + type)], ["url": .string(part), "_value\(type)": .object(["id": .string("x")])])
            json["extension"] = .array((json["extension"]?.elements ?? []) + [empty])
        }
        let version = try TaskVersion(Self.decode(json))
        #expect(version.userInfo == ["known": 1])
        var store = ResourceStore()
        store.load(json)
        let state = SchedulerState(store.snapshot(generation: 0))
        #expect(state.unsupported.isEmpty)
        #expect(state.occurrences(in: "2026-01-05"..."2026-01-05").map(\.version?.userInfo) == [["known": 1]])
    }

    // MARK: Texts

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func textFromADictionaryOfTranslations() throws {
        let german = try #require(LocalizationKey("de-DE"))
        let spanish = try #require(LocalizationKey("es-US"))
        #expect(TaskDefinition.Text(LocalizationsDictionary<String>()) == nil)
        #expect(TaskDefinition.Text([german: "Titel", .enUS: "Title", spanish: "Título"]) == TaskDefinition.Text(
            "Title",
            language: "en-US",
            translations: ["de-DE": "Titel", "es-US": "Título"]
        ))
        #expect(TaskDefinition.Text([spanish: "Título", german: "Titel"]) == TaskDefinition.Text("Titel", language: "de-DE", translations: ["es-US": "Título"]))
    }

    /// Swift treats both as equal, but other platforms don't.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func textsAreComparedCharacterByCharacter() {
        #expect(TaskDefinition.Text("Caf\u{E9}") != TaskDefinition.Text("Cafe\u{301}"))
        #expect(TaskDefinition.Text("x", translations: ["fr": "Caf\u{E9}"]) != TaskDefinition.Text("x", translations: ["fr": "Cafe\u{301}"]))
        #expect(TaskDefinition.Text("x", translations: ["fr": "é"]) != TaskDefinition.Text("x", translations: ["de": "é"]))
        #expect(TaskDefinition.Text("x", language: "en") != TaskDefinition.Text("x"))
        #expect(Set(["y", "y", "z"].map { TaskDefinition.Text("x", language: "en", translations: ["fr": $0]) }).count == 2)
    }

    /// The translations of a version that can't be decoded aren't lost, because a done occurrence shows what the user saw.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func textsOfAnUndecodableVersion() throws {
        var json = try Self.example("version")
        json["priority"] = .string("unknown")
        json["language"] = .string("en")
        let version = try #require(StoredVersion(undecodable: json, reason: ""))
        #expect(version.title == TaskDefinition.Text("Measure your blood pressure", language: "en", translations: ["de": "Blutdruck messen"]))
        #expect(version.instructions == TaskDefinition.Text("Sit down and rest for five minutes first.", language: "en"))
        json["code"]?["text"] = .string("")
        #expect(StoredVersion(undecodable: json, reason: "")?.title == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func choosingATranslation() {
        let text = TaskDefinition.Text("Title", language: "en-US", translations: ["de-DE": "Titel", "es-US": "Título"])
        #expect(text.localized(for: ["de-AT"]) == "Titel")
        #expect(text.localized(for: ["fr-FR", "es-ES", "de-DE"]) == "Título")
        #expect(text.localized(for: ["en-GB", "de-DE"]) == "Title")
        #expect(text.localized(for: ["fr-FR"]) == "Title")
        #expect(text.localized(for: []) == "Title")
        #expect(TaskDefinition.Text("Titre", language: "fr", translations: ["en": "Title"]).localized(for: []) == "Titre")
        // The app itself wouldn't use simplified Chinese for this user either. Cantonese and Nynorsk have no translation, but a similar language does.
        let chinese = TaskDefinition.Text("Title", language: "en", translations: ["zh-Hans": "标题"])
        #expect(chinese.localized(for: ["zh-Hant-TW", "en-TW"]) == "Title")
        #expect(chinese.localized(for: ["zh-Hans-SG", "en-SG"]) == "标题")
        #expect(TaskDefinition.Text("Title", language: "en", translations: ["zh-Hant": "標題"]).localized(for: ["yue-Hant-HK", "en-HK"]) == "標題")
        #expect(TaskDefinition.Text("Title", language: "en", translations: ["nb": "Tittel"]).localized(for: ["nn-NO"]) == "Tittel")
        let unknownLanguage = TaskDefinition.Text("Title", translations: ["de": "Titel"])
        #expect(unknownLanguage.localized(for: ["de-DE", "en-US"]) == "Titel")
        #expect(unknownLanguage.localized(for: ["en-US", "de-DE"]) == "Title")
    }
}
