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


/// Tests every row of "What happens to each task" in `docs/fhir-scheduler/behavior.md`, and the rules below the table.
///
/// The random histories in `RegistrationSimulationTests` check that the rules work together. These tests pin down what each of them does.
@Suite
struct RegistrationPlannerTests {
    /// The stored resources of one user, and a device that changes them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    struct Device {
        static let set = "https://example.org/my-app/task-sets/main"
        static let task = TaskIdentifier(system: "https://example.org/my-app/tasks", value: "bp")

        var store = ResourceStore()
        var today: LocalDate
        private var sequence = 0

        var versions: [StoredVersion] {
            let state = SchedulerState(store.snapshot(generation: 0))
            return (state.histories[Self.task]?.versions ?? []).sorted { $1.wasWritten(after: $0) }
        }

        /// The JSON of the version, if there is only one.
        var onlyVersion: LosslessJSONValue? {
            store.count == 1 ? versions.first.flatMap { store.json(of: "ServiceRequest/" + $0.id) } : nil
        }

        init(today: LocalDate) {
            self.today = today
        }

        static func definition(_ title: TaskDefinition.Text = "v1", schedule: TaskSchedule) -> TaskDefinition {
            definition(title, schedule)
        }

        static func definition(_ title: TaskDefinition.Text = "v1", _ schedule: TaskSchedule = .daily()) -> TaskDefinition {
            TaskDefinition(id: task.value, title: title, schedule: schedule)
        }

        mutating func planner() throws -> RegistrationPlanner {
            sequence += 1
            return RegistrationPlanner(
                subject: "Patient/x",
                identifierSystem: Self.task.system,
                today: today,
                now: try ExchangeInstant.fhirDateTime(TimeZone.gmt.start(of: today).addingTimeInterval(TimeInterval(sequence)))
            )
        }

        mutating func plan(_ tasks: [TaskDefinition], revision: Int, run: Int = 1, set: String = set) throws -> RegistrationPlanner.Plan {
            try planner().plan(
                registering: tasks,
                as: FHIRScheduler.TaskSetRevision(set: set, run: run, revision: revision),
                in: SchedulerState(store.snapshot(generation: 0))
            )
        }

        @discardableResult
        mutating func register(_ tasks: [TaskDefinition], revision: Int, run: Int = 1, set: String = set) throws -> [[FHIRScheduler.Change]] {
            try apply(try plan(tasks, revision: revision, run: run, set: set))
        }

        @discardableResult
        mutating func end(run: Int, on date: LocalDate) throws -> [[FHIRScheduler.Change]] {
            try apply(try planner().plan(ending: Self.set, run: run, on: date, in: SchedulerState(store.snapshot(generation: 0))))
        }

        private mutating func apply(_ plan: RegistrationPlanner.Plan) throws -> [[FHIRScheduler.Change]] {
            #expect(plan.issues.isEmpty)
            for changes in plan.units {
                try store.apply(changes)
            }
            return plan.units
        }

        /// Stores a version as it arrives from another device or from a server.
        mutating func receive(
            _ title: TaskDefinition.Text,
            id: String,
            revision: Int? = nil,
            from firstDay: LocalDate,
            until lastDay: LocalDate? = nil,
            status: RequestStatus = .active,
            authoredOn: DateTime
        ) throws {
            let registration = FHIRScheduler.TaskSetRevision(set: Self.set, run: 1, revision: revision ?? 0)
            var serviceRequest = ServiceRequest(
                Self.definition(title),
                id: id,
                task: Self.task,
                subject: "Patient/x",
                registration: registration,
                schedule: StoredSchedule(
                    rhythm: .daily(every: 1),
                    times: [],
                    duration: nil,
                    statedStartDate: firstDay,
                    triggers: [],
                    period: ActivePeriod(firstDay: firstDay, lastDay: lastDay)
                ),
                replacing: nil,
                authoredOn: authoredOn
            )
            if revision == nil {
                serviceRequest.extension = nil
            }
            serviceRequest.status = FHIRPrimitive(status)
            store.load(try LosslessJSONValue(encoding: serviceRequest))
        }
    }

    // MARK: First version

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func firstVersionBeginsTodayAndCountsFromToday() throws {
        var device = Device(today: "2027-01-05")
        #expect(try device.register([Device.definition()], revision: 1).count == 1)
        let version = try #require(device.versions.first?.supported)
        #expect(version.firstDay == "2027-01-05")
        #expect(version.lastDay == nil)
        #expect(version.schedule.start == .on("2027-01-05"))
        #expect(version.serviceRequest.replaces == nil)
        #expect(version.id == RegistrationPlanner.versionID(
            subject: "Patient/x",
            task: Device.task,
            revision: FHIRScheduler.TaskSetRevision(set: Device.set, run: 1, revision: 1)
        ))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [("2027-01-20", "2027-01-20"), ("2026-12-01", "2027-01-05")])
    func firstVersionBeginsOnTheStartDateIfItIsInTheFuture(startDate: String, firstDay: String) throws {
        let startDate = try #require(LocalDate(startDate))
        for start in [TaskSchedule.Start.on(startDate), .initially(startDate)] {
            var device = Device(today: "2027-01-05")
            try device.register([Device.definition("v1", .daily(every: 2, starting: start))], revision: 1)
            let version = try #require(device.versions.first?.supported)
            #expect(version.firstDay == LocalDate(firstDay))
            #expect(version.schedule.start == .on(startDate))
        }
    }

    /// The user already had the task before, for example in another scheduler.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [
        ("2026-12-01", "2026-12-20", "2026-12-20"),
        ("2026-12-01", "2026-11-20", "2026-12-01"),
        ("2026-12-01", "2027-01-20", "2027-01-05"),
        ("2027-01-20", "2026-12-20", "2027-01-20")
    ])
    func firstVersionBeginsOnTheFirstDayThatTheAppSets(startDate: String, firstDay: String, expected: String) throws {
        var device = Device(today: "2027-01-05")
        var definition = Device.definition("v1", .daily(every: 2, starting: .initially(try #require(LocalDate(startDate)))))
        definition.firstDay = LocalDate(firstDay)
        try device.register([definition], revision: 1)
        #expect(device.versions.first?.supported?.firstDay == LocalDate(expected))
        // It is only used once.
        definition.firstDay = "2026-12-02"
        #expect(try device.register([definition], revision: 2).isEmpty)
        definition.title = "v3"
        try device.register([definition], revision: 3)
        #expect(device.versions.last?.supported?.firstDay == "2027-01-05")
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func countsFromTheFirstDayWithoutAStartDate() throws {
        var device = Device(today: "2027-01-05")
        var definition = Device.definition("v1", .daily(every: 3))
        definition.firstDay = "2027-01-01"
        try device.register([definition], revision: 1)
        let version = try #require(device.versions.first?.supported)
        #expect(version.schedule.start == .on("2027-01-01"))
        #expect(version.firstDay == "2027-01-01")
    }

    /// The task is stored already, although it never applied.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resumedTaskDoesNotUseItsFirstDayAgain() throws {
        for schedule in [TaskSchedule.once(), .daily()] {
            var device = Device(today: "2027-01-05")
            var definition = Device.definition("v1", schedule)
            definition.firstDay = "2027-01-05"
            try device.register([definition], revision: 1)
            try device.end(run: 1, on: "2027-01-05")
            device.today = "2027-01-07"
            try device.register([definition], revision: 1, run: 2)
            #expect(device.versions.filter { $0.status == .active }.map(\.period?.firstDay) == (schedule.rhythm == .once ? [] : ["2027-01-07"]))
        }
    }

    /// The task of a study counts from the day on which the user has joined again, but never overlaps with what is left of the last run.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [("2027-01-07", "2027-01-10"), ("2027-01-14", "2027-01-14"), (nil, "2027-01-20")] as [(LocalDate?, LocalDate)])
    func firstDayInALaterRun(endOfFirstRun: LocalDate?, expected: LocalDate) throws {
        var device = Device(today: "2027-01-05")
        var definition = Device.definition()
        definition.appliesFromEarliestDay = true
        definition.earliestDay = "2027-01-05"
        try device.register([definition], revision: 1)
        device.today = "2027-01-20"
        if let endOfFirstRun {
            try device.end(run: 1, on: endOfFirstRun)
        }
        definition.earliestDay = "2027-01-10"
        try device.register([definition], revision: 1, run: 2)
        #expect(device.versions.filter { $0.status == .active }.map(\.period?.firstDay) == [expected])
        // Another revision of the same run changes it from today on.
        device.today = "2027-01-25"
        definition.title = "v2"
        try device.register([definition], revision: 2, run: 2)
        #expect(device.versions.filter { $0.status == .active }.map(\.period?.firstDay) == ["2027-01-25"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatIsOverIsWrittenIfItAppliedBefore() throws {
        var device = Device(today: "2027-01-05")
        var definition = Device.definition("v1", .once(on: "2027-01-02"))
        definition.firstDay = "2027-01-01"
        #expect(try device.register([definition], revision: 1).count == 1)
        #expect(device.versions.first?.supported?.firstDay == "2027-01-02")
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func versionThatWouldNeverBeDueIsNotWritten() throws {
        var device = Device(today: "2027-01-05")
        let tasks: [TaskSchedule] = [
            .once(on: "2027-01-04"),
            .daily(ending: .on("2027-01-04")),
            .weekly(on: .monday, ending: .on("2027-01-10")),
            .daily(starting: .on("2026-12-01"), ending: .after(occurrences: 5))
        ]
        for schedule in tasks {
            #expect(try device.register([Device.definition("v1", schedule)], revision: 1).isEmpty)
        }
        #expect(try device.register([Device.definition("v1", .once(on: "2027-01-05"))], revision: 1).count == 1)
    }

    // MARK: Changes

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changeAppliesFromTodayAndKeepsTheStartDate() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1", .weekly(every: 2))], revision: 1)
        device.today = "2027-02-10"
        let units = try device.register([Device.definition("v2", .weekly(every: 2))], revision: 2)
        // Both changes have to be one unit. Otherwise, the task can disappear.
        #expect(units.count == 1)
        #expect(units.first?.count == 2)
        let old = try #require(device.versions.first)
        let new = try #require(device.versions.last?.supported)
        #expect(old.status == .ended)
        #expect(old.period?.lastDay == "2027-02-09")
        #expect(old.endedBy == FHIRScheduler.TaskSetRevision(set: Device.set, run: 1, revision: 2))
        #expect(new.firstDay == "2027-02-10")
        #expect(new.schedule.start == .on("2027-01-05"))
        #expect(new.serviceRequest.replaces?.first?.serviceRequestID == old.id)
        // Registering the same again changes nothing.
        #expect(try device.register([Device.definition("v2", .weekly(every: 2))], revision: 2).isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changeOnTheFirstDayVoidsTheOldVersion() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        try device.register([Device.definition("v2")], revision: 2)
        #expect(device.versions.map(\.status) == [.void, .active])
        #expect(device.versions.last?.period?.firstDay == "2027-01-05")
        #expect(device.versions.last?.supported?.serviceRequest.replaces == nil)
        #expect(device.versions.first?.endedBy?.revision == 2)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changeOnTheSecondDayKeepsTheFirst() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        device.today = "2027-01-06"
        try device.register([Device.definition("v2")], revision: 2)
        #expect(device.versions.first?.status == .ended)
        #expect(device.versions.first?.period == ActivePeriod(firstDay: "2027-01-05", lastDay: "2027-01-05"))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func startDate() throws {
        func startDate(first: TaskSchedule.Start, then second: TaskSchedule.Start) throws -> (LocalDate?, Int) {
            var device = Device(today: "2027-01-05")
            try device.register([Device.definition("v1", .daily(every: 2, starting: first))], revision: 1)
            device.today = "2027-01-10"
            try device.register([Device.definition("v1", .daily(every: 2, starting: second))], revision: 2)
            return (device.versions.last?.supported?.storedSchedule.startDate, device.versions.count)
        }
        #expect(try startDate(first: .whenRegistered, then: .whenRegistered) == ("2027-01-05", 1))
        #expect(try startDate(first: .initially("2027-01-02"), then: .initially("2027-01-03")) == ("2027-01-02", 1))
        #expect(try startDate(first: .on("2027-01-02"), then: .whenRegistered) == ("2027-01-02", 1))
        #expect(try startDate(first: .on("2027-01-02"), then: .on("2027-01-02")) == ("2027-01-02", 1))
        #expect(try startDate(first: .on("2027-01-02"), then: .on("2027-01-03")) == ("2027-01-03", 2))
        #expect(try startDate(first: .whenRegistered, then: .on("2027-01-05")) == ("2027-01-05", 1))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func everythingThatTheAppDefinesIsCompared() throws {
        let original = TaskDefinition(
            id: Device.task.value,
            title: TaskDefinition.Text("Title", language: "en", translations: ["de": "Titel"]),
            instructions: TaskDefinition.Text("Instructions", language: "en"),
            category: .measurement,
            schedule: .weekly(every: 2, on: .monday, .friday, at: "09:00", lasting: .minutes(30), ending: .on("2027-06-01")),
            completionPolicy: .during,
            reminder: .at("08:45"),
            component: "https://example.org/Questionnaire/bp|1.0",
            userInfo: ["device": "caf\u{E9}", "attempts": 3, "dose": 2.5, "isUrgent": true]
        )
        let changes: [(inout TaskDefinition) -> Void] = [
            { $0.title = TaskDefinition.Text("Title", language: "en", translations: ["de": "Überschrift"]) },
            { $0.title = TaskDefinition.Text("Title", language: "en") },
            { $0.title = TaskDefinition.Text("Title", language: "en-US", translations: ["de": "Titel"]); $0.instructions = TaskDefinition.Text("Instructions", language: "en-US") },
            { $0.instructions = TaskDefinition.Text("Other", language: "en") },
            { $0.instructions = nil },
            { $0.category = .questionnaire },
            { $0.schedule.rhythm = .weekly(every: 2, weekdays: [.monday]) },
            { $0.schedule.times = ["09:30"] },
            { $0.schedule.duration = .minutes(31) },
            { $0.schedule.end = .on("2027-06-02") },
            { $0.schedule.end = .never },
            { $0.completionPolicy = .anytime },
            { $0.reminder = .atStart },
            { $0.component = "https://example.org/Questionnaire/bp|1.1" },
            { $0.userInfo["device"] = "cafe\u{301}" },
            { $0.userInfo["attempts"] = "3" },
            { $0.userInfo["dose"] = 2.51 },
            { $0.userInfo["isUrgent"] = nil },
            { $0.userInfo["other"] = "new" },
            { $0.userInfo = [:] }
        ]
        for (index, change) in changes.enumerated() {
            var device = Device(today: "2027-01-05")
            try device.register([original], revision: 1)
            device.today = "2027-01-06"
            #expect(try device.register([original], revision: 2).isEmpty)
            var changed = original
            change(&changed)
            #expect(try device.register([changed], revision: 3).count == 1, "Change \(index)")
        }
    }

    /// Another device of the user can already be a day ahead, and an ended version can't be changed again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changeWaitsForAVersionThatAnotherDeviceEndedLater() throws {
        var device = Device(today: "2027-01-01")
        try device.register([Device.definition("v1")], revision: 1)
        device.today = "2027-01-11"
        try device.register([], revision: 2)
        #expect(device.versions.first?.period?.lastDay == "2027-01-10")
        // This device is still on 9 January.
        device.today = "2027-01-09"
        try device.register([Device.definition("v3")], revision: 3)
        #expect(device.versions.last?.period?.firstDay == "2027-01-11")
    }

    // MARK: Out of date apps

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func olderRevisionChangesNothing() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v2")], revision: 2)
        #expect(try device.register([Device.definition("v1")], revision: 1).isEmpty)
        #expect(try device.register([], revision: 1).isEmpty)
        device.today = "2027-01-07"
        try device.register([], revision: 3)
        #expect(try device.register([Device.definition("v2")], revision: 2).isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func lateVersionIsEndedByTheRevisionThatMadeItLate() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v3")], revision: 3)
        try device.receive("v2", id: "late", revision: 2, from: "2027-01-05", authoredOn: "2027-01-05T20:00:00Z")
        device.today = "2027-01-07"
        // Revision 5 has the same content as revision 3, so it only cleans up.
        let units = try device.register([Device.definition("v3")], revision: 5)
        guard case let .end(id, lastDay, revision, change) = units.first?.first else {
            Issue.record("\(units)")
            return
        }
        #expect(units.map(\.count) == [1])
        #expect(id == "late")
        #expect(lastDay == "2027-01-06")
        #expect(revision == FHIRScheduler.TaskSetRevision(set: Device.set, run: 1, revision: 3))
        #expect(UUID(uuidString: change) != nil)
    }

    /// The late version has a later active period, but it must not count as the latest one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func lateVersionIsNotTheLatest() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v3")], revision: 3)
        try device.receive("v2", id: "late", revision: 2, from: "2027-01-08", authoredOn: "2027-01-08T00:00:00Z")
        device.today = "2027-01-09"
        #expect(try device.register([Device.definition("v3")], revision: 5).map(\.count) == [1])
        #expect(try device.register([Device.definition("v2")], revision: 6).map(\.count) == [2])
        // It isn't late any more after it was ended, and it is the one that applied on the last day before the change.
        #expect(device.versions.last?.supported?.serviceRequest.replaces?.map(\.serviceRequestID) == ["late"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func replacedVersionIsNeverALateOne() throws {
        var device = Device(today: "2027-01-05")
        try device.receive("v3", id: "current", revision: 3, from: "2027-01-05", until: "2027-01-31", authoredOn: "2027-01-05T08:00:00Z")
        try device.receive("v2", id: "late", revision: 2, from: "2027-01-04", authoredOn: "2027-01-04T08:00:00Z")
        device.today = "2027-01-09"
        #expect(try device.register([Device.definition("v4")], revision: 4).map(\.count) == [3])
        #expect(device.versions.last?.supported?.serviceRequest.replaces?.map(\.serviceRequestID) == ["current"])
    }

    /// Which version is the latest one depends on their ends after the change, not before it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func replacedVersionIsTheLatestOneAfterTheChange() throws {
        var device = Device(today: "2027-01-03")
        try device.receive("v1", id: "ended", revision: 1, from: "2027-01-01", until: "2027-01-03", status: .revoked, authoredOn: "2027-01-01T08:00:00Z")
        try device.receive("v1", id: "open", revision: 1, from: "2027-01-01", authoredOn: "2027-01-01T09:00:00Z")
        try device.register([Device.definition("v4")], revision: 4)
        let new = try #require(device.versions.last?.supported)
        #expect(new.firstDay == "2027-01-04")
        #expect(device.versions.first { $0.id == "open" }?.period?.lastDay == "2027-01-02")
        #expect(new.serviceRequest.replaces?.map(\.serviceRequestID) == ["ended"])
    }

    /// Late versions are also ended if a server acted last, and together with a first version.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func lateVersionsEndInEveryRow() throws {
        // A server has ended the version of revision 3, and then a version of revision 2 arrived.
        var device = Device(today: "2027-01-10")
        try device.receive("v3", id: "three", revision: 3, from: "2027-01-01", until: "2027-01-04", status: .revoked, authoredOn: "2027-01-01T08:00:00Z")
        try device.receive("v2", id: "late", revision: 2, from: "2027-01-02", authoredOn: "2027-01-02T08:00:00Z")
        #expect(try device.register([Device.definition("v4")], revision: 4).map { $0.map(\.reference) } == [["ServiceRequest/late"]])
        // The cleanup must not hide that the server acted last. The task stays ended, however often the app starts.
        #expect(try device.register([Device.definition("v4")], revision: 4).isEmpty)
        #expect(try device.register([Device.definition("v5")], revision: 5).isEmpty)

        // The version of revision 3 was ended by the app on its first day, so there is no latest version.
        device = Device(today: "2027-01-05")
        try device.register([Device.definition("v3")], revision: 3)
        try device.register([], revision: 4)
        try device.receive("v2", id: "late", revision: 2, from: "2027-01-04", authoredOn: "2027-01-04T08:00:00Z")
        #expect(try device.register([Device.definition("v5")], revision: 5).map(\.count) == [2])
        #expect(device.versions.last?.supported?.title == "v5")
    }

    /// A task that is due once is over on this device, but it is still the day before on another one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func revisionThatEndedATaskDoesNotWriteItOnAnotherDevice() throws {
        var device = Device(today: "2027-01-05")
        try device.receive("v1", id: "one", revision: 1, from: "2027-01-01", until: "2027-01-02", authoredOn: "2027-01-01T00:00:00Z")
        let once = Device.definition("v2", .once(on: "2027-01-04"))
        #expect(try device.register([once], revision: 2).map(\.count) == [1])
        device.today = "2027-01-04"
        #expect(try device.register([once], revision: 2).isEmpty)
    }

    /// A one-time task or a schedule that ends can still be due today.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func versionThatEndsTodayIsWritten() throws {
        var device = Device(today: "2027-01-05")
        #expect(try device.register([Device.definition("v1", .daily(ending: .on("2027-01-05")))], revision: 1).count == 1)
        #expect(device.versions.first?.period == ActivePeriod(firstDay: "2027-01-05", lastDay: "2027-01-05"))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func revisionThatEndedTheTaskAlsoEndsAVersionThatArrivesLater() throws {
        var device = Device(today: "2027-01-05")
        try device.receive("v1", id: "one", revision: 1, from: "2027-01-01", authoredOn: "2027-01-01T00:00:00Z")
        // Revision 3 turns it into a task that was due once and is over, so there is no new version.
        let overdue = Device.definition("v3", .once(on: "2027-01-03"))
        #expect(try device.register([overdue], revision: 3).map(\.count) == [1])
        #expect(try device.register([overdue], revision: 3).isEmpty)
        try device.receive("v2", id: "two", revision: 2, from: "2027-01-04", authoredOn: "2027-01-04T00:00:00Z")
        #expect(try device.register([overdue], revision: 3).map { $0.map(\.reference) } == [["ServiceRequest/two"]])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func forgottenRevisionIsReported() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        let plan = try device.plan([Device.definition("v2")], revision: 1)
        #expect(plan.units.isEmpty)
        #expect(plan.issues == [.revisionNotIncreased(task: Device.task, revision: 1)])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskOfAnotherSetIsReported() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        let plan = try device.plan([Device.definition("v2")], revision: 2, set: "https://example.org/other")
        #expect(plan.units.isEmpty)
        #expect(plan.issues == [.otherTaskSet(task: Device.task, set: FHIRScheduler.TaskSet(Device.set))])
        #expect(try device.plan([], revision: 2, set: "https://example.org/other").units.isEmpty)
    }

    // MARK: Other authors

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func versionFromAServerStays() throws {
        var device = Device(today: "2027-01-05")
        try device.receive("server", id: "server", from: "2027-01-01", authoredOn: "2027-01-01T00:00:00Z")
        let plan = try device.plan([Device.definition("v1")], revision: 1)
        #expect(plan.units.isEmpty)
        #expect(plan.issues.isEmpty)
        // It doesn't belong to the set, so removing the task from the set doesn't end it either.
        #expect(try device.plan([], revision: 1).units.isEmpty)
    }

    /// The app hasn't forgotten to increase the revision if the version on the user's devices comes from a server.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func adaptedVersionIsNotAForgottenRevision() throws {
        var device = Device(today: "2027-01-05")
        try device.receive("v1", id: "one", revision: 1, from: "2027-01-01", until: "2027-01-03", status: .revoked, authoredOn: "2027-01-01T00:00:00Z")
        try device.receive("adapted", id: "server", from: "2027-01-04", authoredOn: "2027-01-04T00:00:00Z")
        for revision in [1, 2] {
            let plan = try device.plan([Device.definition("v1")], revision: revision)
            #expect(plan.units.isEmpty)
            #expect(plan.issues.isEmpty)
        }
    }

    /// A server can take back a mistake, also one that the scheduler doesn't support or that has no date.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func mistakeThatAServerTookBackDoesNotBlockTheTask() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        let identifier = #""identifier": [{"system": "\#(Device.task.system)", "value": "bp"}]"#
        device.store.load(try LosslessJSONValue(parsing: Data(#"{"resourceType": "ServiceRequest", "id": "x", "status": "entered-in-error", \#(identifier)}"#.utf8)))
        device.today = "2027-01-06"
        #expect(try device.register([Device.definition("v2")], revision: 2).map(\.count) == [2])
    }

    /// The app voided the version, and it can't be decoded because of a field that has nothing to do with the scheduler.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func marksOfAVoidVersionThatCannotBeDecoded() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        try device.end(run: 1, on: "2027-01-05")
        var json = try #require(device.onlyVersion)
        json["priority"] = .string("unknown")
        device.store.load(json)
        #expect(device.versions.first?.supported == nil)
        #expect(device.versions.first?.registration == FHIRScheduler.TaskSetRevision(set: Device.set, run: 1, revision: 1))
        #expect(device.versions.first?.endedBy == FHIRScheduler.TaskSetRevision(set: Device.set, run: 1, revision: nil))
        #expect(try device.register([Device.definition("v1")], revision: 1, run: 2).count == 1)
    }

    /// Only the last mark says who ended a version, also if a part of it that the scheduler doesn't know can't be decoded.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func lastEndMarkCountsEvenIfAnUnknownPartIsInvalid() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        try device.end(run: 1, on: "2027-01-05")
        var json = try #require(device.onlyVersion)
        var marks = try #require(json["extension"]?.elements)
        var last = try #require(marks.last)
        let unknown = LosslessJSONValue.object(["url": .string("x"), "valuePositiveInt": .number("0")])
        var parts = last["extension"]?.elements ?? []
        parts[1]["valuePositiveInt"] = .number("2")
        last["extension"] = .array(parts + [unknown])
        marks.append(last)
        json["extension"] = .array(marks)
        device.store.load(json)
        #expect(device.versions.first?.endedBy == FHIRScheduler.TaskSetRevision(set: Device.set, run: 2, revision: nil))
        #expect(try device.register([Device.definition("v1")], revision: 1, run: 2).isEmpty)
        // FHIR doesn't allow this, but FHIRModels reads it.
        last["_url"] = .object(["id": .string("x")])
        json["extension"] = .array(marks.dropLast() + [last])
        device.store.load(json)
        #expect(device.versions.first?.endedBy?.run == 2)
        // If the last mark itself can't be read, no earlier one takes its place.
        parts[1]["valuePositiveInt"] = .number("0")
        last["extension"] = .array(parts)
        json["extension"] = .array(marks.dropLast() + [last])
        device.store.load(json)
        #expect(device.versions.first?.endedBy == nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatAServerEndedStaysEnded() throws {
        for status in [RequestStatus.revoked, .completed, .enteredInError] {
            var device = Device(today: "2027-01-05")
            try device.receive("v1", id: "one", revision: 1, from: "2027-01-01", until: "2027-01-03", status: status, authoredOn: "2027-01-01T00:00:00Z")
            #expect(try device.plan([Device.definition("v2")], revision: 2).units.isEmpty, "\(status)")
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unsupportedVersionBlocksTheTask() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        let json = #"{"resourceType": "ServiceRequest", "id": "new", "status": "active", "identifier": [{"system": "\#(Device.task.system)", "value": "bp"}]}"#
        device.store.load(try LosslessJSONValue(parsing: Data(json.utf8)))
        #expect(try device.plan([Device.definition("v2")], revision: 2).units.isEmpty)
        #expect(try device.plan([], revision: 2).units.isEmpty)
        #expect(try device.planner().plan(ending: Device.set, run: 1, on: "2027-01-05", in: SchedulerState(device.store.snapshot(generation: 0))).units.isEmpty)
    }

    // MARK: Removing and ending

    /// Another study of the same user goes on.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endingASetLeavesOtherSetsAlone() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        let other = "https://example.org/other"
        #expect(try device.register([TaskDefinition(id: "other", title: "Other", schedule: .daily())], revision: 1, set: other).count == 1)
        let version = try #require(device.versions.first)
        #expect(try device.end(run: 1, on: "2027-01-05").map { $0.map(\.reference) } == [["ServiceRequest/\(version.id)"]])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endingWithADateInThePast() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        device.today = "2027-01-20"
        // The user had already left before the task began.
        try device.end(run: 1, on: "2027-01-03")
        #expect(device.versions.first?.status == .void)
    }

    /// The end of a run counts as newer than every revision, also than the largest one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func orderOfRevisions() {
        let end = FHIRScheduler.TaskSetRevision(set: Device.set, run: 1, revision: nil)
        let largest = FHIRScheduler.TaskSetRevision(set: Device.set, run: 1, revision: Int(Int32.max))
        let nextRun = FHIRScheduler.TaskSetRevision(set: Device.set, run: 2, revision: 0)
        #expect(end.isNewer(than: largest) && !largest.isNewer(than: end))
        #expect(nextRun.isNewer(than: end) && !end.isNewer(than: nextRun))
        #expect(!end.isNewer(than: end) && !largest.isNewer(than: largest))
    }

    /// A server brings a task back by copying an ended version, with the extension that says who ended it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func copyOfAnEndedVersionCanBeEndedAgain() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 1)
        device.today = "2027-01-10"
        try device.register([], revision: 2)
        let ended = try #require(device.versions.first)
        var copy = try #require(device.store.json(of: "ServiceRequest/\(ended.id)"))
        copy["id"] = .string("copy")
        copy["status"] = .string("active")
        copy["occurrenceTiming"]?["repeat"]?["boundsPeriod"] = .object(["start": .string("2027-01-10")])
        device.store.load(copy)
        #expect(device.versions.first { $0.id == "copy" }?.endedBy == nil)
        device.today = "2027-01-15"
        #expect(try device.register([], revision: 3).map { $0.map(\.reference) } == [["ServiceRequest/copy"]])
        let endedCopy = try #require(device.versions.first { $0.id == "copy" })
        #expect(endedCopy.endedBy?.revision == 3)
        #expect(endedCopy.supported != nil)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func removedTaskIsGoneRightAwayAndCanComeBack() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1", .daily(every: 2))], revision: 1)
        device.today = "2027-01-08"
        try device.register([], revision: 2)
        #expect(device.versions.first?.period?.lastDay == "2027-01-07")
        #expect(device.versions.first?.endedBy?.revision == 2)
        #expect(try device.register([], revision: 2).isEmpty)
        device.today = "2027-01-20"
        try device.register([Device.definition("v1", .daily(every: 2))], revision: 3)
        let version = try #require(device.versions.last?.supported)
        #expect(version.firstDay == "2027-01-20")
        #expect(version.schedule.start == .on("2027-01-05"))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endingKeepsAnEarlierEnd() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1", .daily(ending: .on("2027-01-07")))], revision: 1)
        device.today = "2027-01-20"
        try device.register([], revision: 2)
        #expect(device.versions.first?.period?.lastDay == "2027-01-07")
        #expect(device.versions.first?.status == .ended)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func endingAndResumingARun() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1", .weekly(every: 2))], revision: 4)
        device.today = "2027-01-20"
        // The user left on 18 January.
        try device.end(run: 1, on: "2027-01-18")
        #expect(device.versions.first?.period?.lastDay == "2027-01-17")
        #expect(device.versions.first?.endedBy == FHIRScheduler.TaskSetRevision(set: Device.set, run: 1, revision: nil))
        // A device that doesn't know about the end can't bring the tasks back, not even with a newer revision.
        #expect(try device.register([Device.definition("v2", .weekly(every: 2))], revision: 9).isEmpty)
        device.today = "2027-02-10"
        try device.register([Device.definition("v1", .weekly(every: 2))], revision: 4, run: 2)
        let resumed = try #require(device.versions.last?.supported)
        #expect(resumed.firstDay == "2027-02-10")
        #expect(resumed.schedule.start == .on("2027-01-05"))
        // A late device ends the first run again. The tasks of the second one stay.
        #expect(try device.end(run: 1, on: "2027-01-18").isEmpty)
        #expect(try device.end(run: 2, on: "2027-02-10").count == 1)
        #expect(device.versions.last?.status == .void)
    }

    /// The user leaves on the first day, so the only version never applied. The start date is kept anyway.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func resumingAfterLeavingOnTheFirstDay() throws {
        // A void version isn't checked, so its start date also counts if something else in it isn't valid or can't be decoded.
        let changes: [(inout LosslessJSONValue) -> Void] = [
            { _ in },
            { $0["patientInstruction"] = .string("") },
            { $0["priority"] = .string("unknown") },
            { $0["extension"] = .array(($0["extension"]?.elements ?? []) + [.object(["url": .string("urn:x"), "valuePositiveInt": .number("0")])]) }
        ]
        for (schedule, expected, change) in changes.flatMap({ [(TaskSchedule.once(), 0, $0), (.weekly(every: 2), 1, $0)] }) {
            var device = Device(today: "2027-01-05")
            try device.register([Device.definition("v1", schedule)], revision: 4)
            try device.end(run: 1, on: "2027-01-05")
            var json = try #require(device.onlyVersion)
            change(&json)
            device.store.load(json)
            #expect(device.versions.map(\.status) == [.void])
            device.today = "2027-01-06"
            #expect(try device.register([Device.definition("v1", schedule)], revision: 4, run: 2).count == expected)
            #expect(expected == 0 || device.versions.last?.supported?.schedule.start == .on("2027-01-05"))
        }
    }

    /// Resuming writes all tasks again, also if a version of the earlier run is still active because its end hasn't arrived.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newRunReplacesTheSameContent() throws {
        var device = Device(today: "2027-01-05")
        try device.register([Device.definition("v1")], revision: 4)
        device.today = "2027-01-20"
        #expect(try device.register([Device.definition("v1")], revision: 4, run: 2).map(\.count) == [2])
    }

    // MARK: Tasks that follow others

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUpIsAlwaysStored() throws {
        var device = Device(today: "2027-01-04")
        let schedule = TaskSchedule.once(at: "12:00", starting: .after([.init(task: "a", days: 5), .init(task: "b", days: 2)]))
        try device.register([Device.definition(schedule: schedule)], revision: 1)
        #expect(device.versions.map(\.period) == [ActivePeriod(firstDay: "2027-01-04", lastDay: nil)])
        // Nothing has changed. The order of the tasks that it follows doesn't matter.
        let same = TaskSchedule.once(at: "12:00", starting: .after([.init(task: "b", days: 2), .init(task: "a", days: 5)]))
        #expect(try device.register([Device.definition(schedule: same)], revision: 2).isEmpty)

        device.today = "2027-01-10"
        let other = TaskSchedule.once(at: "12:00", starting: .after([.init(task: "a", days: 7), .init(task: "b", days: 2)]))
        try device.register([Device.definition(schedule: other)], revision: 3)
        #expect(device.versions.map(\.period) == [
            ActivePeriod(firstDay: "2027-01-04", lastDay: "2027-01-09"), ActivePeriod(firstDay: "2027-01-10", lastDay: nil)
        ])
        // It is stored again after a break, although nobody knows whether it will be due.
        try device.end(run: 1, on: "2027-01-12")
        device.today = "2027-01-20"
        try device.register([Device.definition(schedule: other)], revision: 3, run: 2)
        #expect(device.versions.last?.period == ActivePeriod(firstDay: "2027-01-20", lastDay: nil))
        #expect(device.versions.count == 3)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func followUpWithAnEnd() throws {
        var device = Device(today: "2027-01-04")
        func definition(until end: TaskSchedule.End) -> TaskDefinition {
            Device.definition(schedule: TaskSchedule(rhythm: .once, start: .after("a", days: 5), end: end))
        }
        try device.register([definition(until: .on("2027-01-03"))], revision: 1)
        #expect(device.versions.isEmpty)
        try device.register([definition(until: .on("2027-01-20"))], revision: 2)
        #expect(device.versions.map(\.period) == [ActivePeriod(firstDay: "2027-01-04", lastDay: "2027-01-20")])
        #expect(device.versions.first?.supported?.schedule.end == .on("2027-01-20"))
        device.today = "2027-01-05"
        try device.register([definition(until: .never)], revision: 3)
        #expect(device.versions.map(\.period?.lastDay) == ["2027-01-04", nil])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func taskBecomesAFollowUpOrStopsBeingOne(isFollowUpAtFirst: Bool) throws {
        var device = Device(today: "2027-01-04")
        let schedules: [TaskSchedule] = [.once(starting: .after("a", days: 5)), .daily()]
        try device.register([Device.definition(schedule: schedules[isFollowUpAtFirst ? 0 : 1])], revision: 1)
        device.today = "2027-01-10"
        try device.register([Device.definition(schedule: schedules[isFollowUpAtFirst ? 1 : 0])], revision: 2)
        #expect(device.versions.count == 2)
        // There is no start date to keep, so the task counts from today.
        #expect(device.versions.map(\.startDate) == (isFollowUpAtFirst ? [nil, "2027-01-10"] : ["2027-01-04", nil]))
        #expect(device.versions.last?.supported?.storedSchedule.startDate == (isFollowUpAtFirst ? "2027-01-10" : nil))
        #expect(try device.register([Device.definition(schedule: schedules[isFollowUpAtFirst ? 1 : 0])], revision: 3).isEmpty)
    }
}
