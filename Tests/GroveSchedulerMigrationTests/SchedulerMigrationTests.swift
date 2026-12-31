//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
@_spi(APISupport) @_spi(TestingSupport) @testable import GroveScheduler
@testable import GroveSchedulerMigration
import Testing


// All tests share the main actor, and a time limit includes the time in which a test waits for the others.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct SchedulerMigrationTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let bpAndWalk = [TaskDefinition("bp", .daily(at: "09:00")), TaskDefinition("walk", .daily(at: "09:00"))]

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async throws -> Bool) async rethrows {
        let end = ContinuousClock.now + .seconds(20)
        while try await !condition() {
            guard ContinuousClock.now < end else {
                Issue.record("The condition never became true.", sourceLocation: sourceLocation)
                return
            }
            try? await Swift::Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: What the user sees

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func historyStaysTheSame() async throws {
        let device = Device()
        try device.createOldTask(since: -4, .daily(hour: 9, minute: 0, startingAt: Device.date(-4)))
        try device.completeOldEvents(on: -4, -2)
        let events = try device.oldEvents
        #expect(events == ["bp -4 09:00 done", "bp -3 09:00", "bp -2 09:00 done", "bp -1 09:00", "bp 0 09:00"])

        #expect(try await device.migrate(TaskDefinition("bp", .daily(at: "09:00"))) == .done)
        #expect(device.newOccurrences == events)
        #expect(try device.oldEvents.isEmpty)
        #expect(try device.migration.unimportedOutcomes().isEmpty)
        // The old scheduler keeps its data.
        #expect(try device.old.queryAllOutcomes().count == 2)
        #expect(try await device.migrate(TaskDefinition("bp", .daily(at: "09:00"))) == .done)
        #expect(device.newOccurrences == events)
        #expect(device.new.issues.isEmpty)
    }

    /// The new scheduler only knows the current schedule, so it can't say what was missed before it changed.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func missedOccurrencesGoBackToTheLastChangeOfTheSchedule() async throws {
        let device = Device()
        try device.createOldTask(since: -9, .daily(interval: 2, hour: 9, minute: 0, startingAt: Device.date(-9)))
        try device.completeOldEvents(on: -9, -5)
        try device.createOldTask(since: -4, .daily(interval: 3, hour: 9, minute: 0, startingAt: Device.date(-4)))
        try device.completeOldEvents(on: -1)
        #expect(try device.oldEvents == ["bp -9 09:00 done", "bp -7 09:00", "bp -5 09:00 done", "bp -4 09:00", "bp -1 09:00 done"])

        try await device.migrate(TaskDefinition("bp", .daily(every: 3, at: "09:00")))
        #expect(device.newOccurrences == ["bp -9 09:00 done", "bp -5 09:00 done", "bp -4 09:00", "bp -1 09:00 done"])
    }

    /// A study creates new versions of its tasks when the language changes, and some apps let their tasks start today whenever they are launched.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newVersionWithTheSameTimesIsNoChange() async throws {
        let device = Device()
        for day in -5...0 {
            try device.createOldTask(since: day, .daily(hour: 9, minute: 0, startingAt: Device.date(day)))
        }
        try device.completeOldEvents(on: -5, -3)
        let events = try device.oldEvents
        #expect(events.count == 6)
        // The time of the task changes in the same release.
        try await device.migrate(TaskDefinition("bp", .daily(at: "11:00")))
        #expect(device.newOccurrences == events.map { $0.replacing("09:00", with: "11:00") })
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func rhythmStaysTheSame() async throws {
        let device = Device()
        // It isn't due on the start date in the old scheduler.
        let weekday = LocalDate(Device.date(-2)).weekday
        let schedule = Schedule.weekly(interval: 2, weekday: weekday, hour: 9, minute: 0, startingAt: Device.date(-40))
        try device.createOldTask(since: -40, schedule)
        let events = try device.oldEvents
        #expect(events.count >= 2)
        try await device.migrate(TaskDefinition("bp", .weekly(every: 2, on: weekday, at: "09:00")))
        #expect(device.newOccurrences == events)
        let upcoming = try #require(schedule.occurrences(in: Device.date(1)..<Device.date(20)).first { _ in true })
        let next = try #require(device.new.occurrences(in: device.today.adding(days: 1)...device.today.adding(days: 20)).first)
        #expect(next.start() == upcoming.start)
    }

    /// The task is due every 2 days, and a new version has changed on which of them.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func rhythmOfTheLastVersionCounts() async throws {
        let device = Device()
        for day in [-9, -6, -4] {
            try device.createOldTask(since: day, .daily(interval: 2, hour: 9, minute: 0, startingAt: Device.date(day)))
        }
        #expect(try device.oldEvents.map { $0.split(separator: " ")[1] } == ["-9", "-7", "-6", "-4", "-2", "0"])
        try await device.migrate(TaskDefinition("bp", .daily(every: 2, at: "09:00")))
        #expect(device.newOccurrences == ["bp -6 09:00", "bp -4 09:00", "bp -2 09:00", "bp 0 09:00"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func startDateThatTheAppKnowsIsNotReplaced() async throws {
        let device = Device()
        try device.createOldTask(since: -5, .daily(interval: 2, hour: 9, minute: 0, startingAt: Device.date(-5)))
        try await device.migrate(TaskDefinition("bp", .daily(every: 2, at: "09:00", starting: .on(device.today.adding(days: -4)))))
        // The old and the new schedule never agree, so nothing was missed.
        #expect(device.newOccurrences == ["bp 0 09:00"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func taskThatIsDueOnceStaysOpenOrDone(isDone: Bool) async throws {
        let device = Device()
        try device.createOldTask(since: -9, .once(at: Device.date(-7, hour: 14, minute: 37)))
        if isDone {
            try device.completeOldEvents(on: -7)
        }
        // A study has moved it by two days since.
        try await device.migrate(TaskDefinition("bp", .once(on: device.today.adding(days: -5))))
        #expect(device.newOccurrences == [isDone ? "bp -5 all day done" : "bp -5 all day"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func wholeDays() async throws {
        let device = Device()
        try device.createOldTask(since: -3, Schedule(startingAt: Device.date(-3), duration: .allDay, recurrence: .daily(calendar: .current)))
        try device.completeOldEvents(on: -2)
        try await device.migrate(TaskDefinition("bp", .daily()))
        #expect(device.newOccurrences == ["bp -3 all day", "bp -2 all day done", "bp -1 all day", "bp 0 all day"])
    }

    /// Midnight in the task's time zone is on another day on a device that is further west or east.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [-9, -6, -1, 0, 1, 6, 9])
    func wholeDaysAfterTravelling(hoursAhead: Int) async throws {
        // No time zone is more than 18 hours away from GMT.
        guard let timeZone = TimeZone(secondsFromGMT: TimeZone.current.secondsFromGMT() + hoursAhead * 3600) else {
            return
        }
        let device = Device()
        try device.createOldTask(since: -8, Device.wholeDays(startingOn: -8, every: 2, in: timeZone))
        try await device.migrate(TaskDefinition("bp", .daily(every: 2)))
        let expected = ["bp -8 all day", "bp -6 all day", "bp -4 all day", "bp -2 all day", "bp 0 all day"]
        #expect(device.newOccurrences == expected)
    }

    /// Yesterday isn't over yet in the time zone of the task, so its event can still be to come.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func missedOccurrencesAfterTravellingEast() async throws {
        let device = Device()
        var calendar = Calendar.current
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: -12 * 3600))
        try device.createOldTask(since: -9, .daily(calendar: calendar, hour: 23, minute: 59, startingAt: Device.date(-9)))
        try await device.migrate(TaskDefinition("bp", .daily(at: "23:59")))
        #expect(device.newOccurrences.count >= 8)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatIsOverKeepsItsCompletions() async throws {
        let device = Device()
        try device.createOldTask(since: -9, .daily(hour: 9, minute: 0, startingAt: Device.date(-9)))
        try device.completeOldEvents(on: -9, -8, -6, -2)
        // The app has limited the task since.
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00", ending: .after(occurrences: 4))))
        #expect(device.newOccurrences == ["bp -9 09:00 done", "bp -8 09:00 done", "bp -6 09:00 done", "bp -2 09:00 done"])
        #expect(try device.oldEvents.isEmpty)
        #expect(try device.migration.unimportedOutcomes().isEmpty)
    }

    /// The end is still to come, but the last occurrence is over.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskWithoutAnyMoreOccurrencesKeepsItsCompletions() async throws {
        let device = Device()
        try device.createOldTask(since: -2, .daily(hour: 9, minute: 0, startingAt: Device.date(-2)))
        try device.completeOldEvents(on: -2)
        let weekday = device.today.adding(days: -2).weekday
        try await device.migrate(TaskDefinition("bp", .weekly(on: weekday, at: "09:00", ending: .on(device.today))))
        #expect(device.newOccurrences == ["bp -2 09:00 done"])
        #expect(try device.oldEvents.isEmpty)
    }

    /// The first old event is today, so there is nothing to compare.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatIsOverAndWasOnlyDoneToday() async throws {
        let device = Device()
        try device.createOldTask(since: 0, .daily(hour: 0, minute: 0, startingAt: Device.date(0)))
        try device.completeOldEvents(on: 0)
        let start = device.today.adding(days: -2)
        try await device.migrate(TaskDefinition("bp", .weekly(on: start.weekday, at: "09:00", starting: .on(start), ending: .on(device.today))))
        #expect(device.newOccurrences == ["bp -2 09:00", "bp 0 00:00 done"])
        #expect(try device.oldEvents.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatIsPausedStaysPaused() async throws {
        let device = Device()
        try device.createOldTask(since: -5, .daily(hour: 9, minute: 0, startingAt: Device.date(-5)))
        try device.completeOldEvents(on: -5)
        try device.createOldTask(since: -2, .daily(hour: 9, minute: 0, startingAt: Device.date(3)))
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        #expect(device.newOccurrences == ["bp -5 09:00 done"])
        #expect(device.new.occurrences(in: device.today...device.today.adding(days: 4)).map(\.date) == [3, 4].map { device.today.adding(days: $0) })
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newTasksHaveNoPast() async throws {
        let device = Device()
        try await device.migrate(TaskDefinition("new", .daily(at: "09:00", starting: .on(device.today.adding(days: -5)))))
        #expect(device.newOccurrences == ["new 0 09:00"])
    }

    // MARK: Which tasks move

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func renamedTasks() async throws {
        let device = Device()
        for id in ["blood-pressure", "blood-pressure-2", "bp", "walk", "gone"] {
            try device.createOldTask(id, since: -2, .daily(hour: 9, minute: 0, startingAt: Device.date(-2)))
        }
        try device.completeOldEvents("blood-pressure", on: -2)
        try device.completeOldEvents("blood-pressure-2", on: -1)
        try device.completeOldEvents("bp", on: -2)
        try device.completeOldEvents("walk", on: -2)
        try device.completeOldEvents("gone", on: -2)
        // The old "bp" was another task, which is called "pressure" now.
        try await device.migrate(
            TaskDefinition("bp", .daily(at: "09:00")),
            TaskDefinition("pressure", .daily(at: "09:00")),
            TaskDefinition("walk", .daily(at: "09:00")),
            renamed: ["blood-pressure": "bp", "blood-pressure-2": "bp", "bp": "pressure"]
        )
        #expect(device.newOccurrences.filter { $0.hasSuffix("done") } == [
            "bp -2 09:00 done",
            "pressure -2 09:00 done",
            "walk -2 09:00 done",
            "bp -1 09:00 done"
        ])
        #expect(Set(try device.oldEvents) == ["gone -2 09:00 done", "gone -1 09:00", "gone 0 09:00"])
        #expect(try device.migration.unimportedOutcomes().map(\.task.id) == ["gone"])

        await #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
            try await device.migrate(TaskDefinition("bp", .daily()), renamed: ["old": "other"], revision: 2)
        }
    }

    /// Without a version, the completions would have nothing to point to.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatTheNewSchedulerDoesNotStoreStaysInTheOldOne() async throws {
        let device = Device()
        try device.createOldTask(since: -2, .daily(hour: 9, minute: 0, startingAt: Device.date(-2)))
        try device.completeOldEvents(on: -2)
        let events = try device.oldEvents
        let isOver = TaskDefinition("bp", .daily(at: "09:00", ending: .on(device.today.adding(days: -9))))
        #expect(try await device.migrate(isOver, TaskDefinition("walk", .daily())) == .done)
        #expect(device.newOccurrences == ["walk 0 all day"])
        #expect(try device.oldEvents == events)
        #expect(try device.migration.unimportedOutcomes().count == 1)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func tasksCanMoveInALaterRelease() async throws {
        let device = Device()
        for id in ["bp", "walk"] {
            try device.createOldTask(id, since: -1, .daily(hour: 9, minute: 0, startingAt: Device.date(-1)))
            try device.completeOldEvents(id, on: -1)
        }
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        #expect(try device.oldEvents == ["walk -1 09:00 done", "walk 0 09:00"])
        #expect(device.newOccurrences == ["bp -1 09:00 done", "bp 0 09:00"])
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")), TaskDefinition("walk", .daily(at: "09:00")), revision: 2)
        #expect(try device.oldEvents.isEmpty)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
    }

    /// The old scheduler still shows a task until the new one has it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func tasksStayInTheOldSchedulerUntilSomeoneIsSignedIn() async throws {
        let device = Device(nil)
        try device.createOldTask(since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
        try device.completeOldEvents(on: 0)
        #expect(try await device.migrate(TaskDefinition("bp", .daily(at: "09:00"))) == .waiting)
        #expect(try device.oldEvents == ["bp 0 09:00 done"])
        #expect(try device.migration.unimportedOutcomes().count == 1)
        try await device.new.connect(to: OnDeviceSchedulerBackend(persistence: .inMemory))
        try await eventually { try device.oldEvents.isEmpty }
        #expect(device.newOccurrences == ["bp 0 09:00 done"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func eventThatIsCompletedAfterItsTaskHasMoved() async throws {
        let device = Device()
        try device.createOldTask(since: -1, .daily(hour: 9, minute: 0, startingAt: Device.date(-1)))
        // A screen that is still open.
        let events = try device.old.queryEvents(for: Device.date(-1)..<Device.date(1))
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        #expect(device.newOccurrences == ["bp -1 09:00", "bp 0 09:00"])
        for event in events {
            try event.complete(ignoreCompletionPolicy: true)
        }
        await eventually { device.newOccurrences == ["bp -1 09:00 done", "bp 0 09:00 done"] }
    }

    // MARK: Deleting the old data

    /// A device on which someone has done both tasks yesterday, before the app contained the new scheduler.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func makeDeviceWithTwoTasks(
        _ backend: (any FHIRScheduler.Backend)?,
        persistence: Scheduler.PersistenceConfiguration = .inMemory
    ) throws -> Device {
        let device = Device(backend, persistence: persistence)
        for id in ["bp", "walk"] {
            try device.createOldTask(id, since: -1, .daily(hour: 9, minute: 0, startingAt: Device.date(-1)))
            try device.completeOldEvents(id, on: -1)
        }
        try device.old.context.save()
        return device
    }

    /// A directory for the old scheduler's data. The scheduler can still use it after the test, so it isn't deleted.
    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func movedTasksAreDeletedTheNextTime() async throws {
        let directory = makeDirectory()
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let occurrences = ["bp -1 09:00 done", "bp 0 09:00"]
        do {
            let device = try makeDeviceWithTwoTasks(backend, persistence: .onDisk(directory: directory))
            // A screen of the old scheduler can still be open.
            let events = try device.old.queryEvents(for: Device.date(0)..<Device.date(1)).filter { $0.task.id == "bp" }
            for _ in 0..<2 {
                try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
                #expect(try device.old.queryAllTasks().count == 2)
                #expect(try device.old.queryAllOutcomes().count == 2)
            }
            #expect(events.map(\.task.id) == ["bp"])
            #expect(device.newOccurrences == occurrences)
        }
        for start in 1...3 {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            #expect(try device.oldEvents == ["walk -1 09:00 done", "walk 0 09:00"])
            #expect(try device.old.queryAllTasks().map(\.id).sorted() == (start == 1 ? ["bp", "walk"] : start == 2 ? ["walk"] : ["bp", "walk"]))
            try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
            #expect(try device.old.queryAllTasks().map(\.id) == ["walk"])
            #expect(try device.old.queryAllOutcomes().map(\.task.id) == ["walk"])
            #expect(try device.migration.unimportedOutcomes().map(\.task.id) == ["walk"])
            #expect(device.newOccurrences == occurrences)
            if start == 2 {
                // `StudyManager` registers its tasks whenever the app starts, also those that have moved.
                try device.createOldTask("bp", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
                try device.old.context.save()
            }
        }
        // The other one can still move in a later release.
        let device = Device(backend, persistence: .onDisk(directory: directory))
        try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 2)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nothingIsDeletedBeforeTheServerHasIt() async throws {
        let directory = makeDirectory()
        let server = TestServer()
        let backend = await ManualServerBackend(server: server)
        do {
            let device = try makeDeviceWithTwoTasks(backend, persistence: .onDisk(directory: directory))
            #expect(try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1) == .done)
            #expect(!device.new.pendingChanges.isEmpty)
        }
        do {
            // The server can be reached, but it hasn't confirmed anything yet.
            let device = Device(backend, persistence: .onDisk(directory: directory))
            _ = try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1)
            #expect(!device.new.pendingChanges.isEmpty)
            #expect(try device.oldEvents.isEmpty)
            #expect(try device.old.queryAllOutcomes().count == 2)
        }
        await backend.send()
        await backend.setOnline(false)
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            #expect(try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1) == .waiting)
            #expect(try device.old.queryAllOutcomes().count == 2)
            // This happens without another call as soon as the server answers.
            await backend.setOnline(true)
            await device.new.refresh()
            try await eventually { try device.old.queryAllTasks().isEmpty }
            #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
        }
    }

    /// The user completes something on a screen of the old scheduler while its task moves, and the app is closed right after that.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionThatIsImportedAtTheNextStart() async throws {
        let directory = makeDirectory()
        let backend = await ManualServerBackend(server: TestServer())
        do {
            let device = try makeDeviceWithTwoTasks(backend, persistence: .onDisk(directory: directory))
            let event = try #require(try device.old.queryEvents(for: Device.date(0)..<Device.date(1)).first { $0.task.id == "bp" })
            try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1)
            await backend.send()
            device.new.disconnect()
            try event.complete(ignoreCompletionPolicy: true)
            try device.old.context.save()
        }
        let occurrences = ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00 done", "walk 0 09:00"]
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1)
            #expect(device.newOccurrences == occurrences)
            // The server can still refuse the completion, which has to be read once more then.
            #expect(device.new.pendingChanges.count == 1)
            #expect(device.old.movedTasks.lastDeletedOutcomes.isEmpty)
            #expect(try device.old.queryAllOutcomes().count == 3)
            await backend.send()
            device.new.disconnect()
        }
        let device = Device(backend, persistence: .onDisk(directory: directory))
        try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1)
        #expect(device.newOccurrences == occurrences)
        #expect(try device.old.queryAllTasks().isEmpty)
    }

    /// What the user has done before they started over has no place in the new scheduler. The app has to decide about it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskStaysIfOneOfItsOutcomesWasNotImported() async throws {
        let directory = makeDirectory()
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        for start in 0..<3 {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            if start == 0 {
                for id in ["bp", "walk"] {
                    try device.createOldTask(id, since: -9, .daily(hour: 9, minute: 0, startingAt: Device.date(-9)))
                }
                try device.completeOldEvents("bp", on: -8, -1)
                try device.completeOldEvents("walk", on: -1)
                // It has to look as if this was done on that day.
                let outcomes = try device.old.queryAllOutcomes()
                for outcome in outcomes {
                    outcome.setValue(forKey: \.completionDate, to: outcome.occurrenceStartDate)
                }
                try device.old.context.save()
            }
            #expect(try await device.migration.setTasks(
                Self.bpAndWalk,
                of: .main,
                revision: 1,
                run: 1,
                renamed: [:],
                of: MovingEnrollment(idPrefix: "", number: 2, start: device.today.adding(days: -5)),
                afterEnding: [],
                preparation: nil
            ) == .done)
            #expect(device.newOccurrences.filter { $0.hasSuffix("done") } == ["bp -1 09:00 done", "walk -1 09:00 done"])
            #expect(try Set(device.old.queryAllTasks().map(\.id)) == (start == 0 ? ["bp", "walk"] : ["bp"]))
            #expect(try device.oldEvents.isEmpty)
            #expect(try device.migration.unimportedOutcomes().map { LocalDate($0.completionDate) } == [device.today.adding(days: -8)])
            if start == 2 {
                try device.migration.deleteEarlierData()
                #expect(try device.old.queryAllTasks().isEmpty)
                #expect(try device.old.queryAllOutcomes().isEmpty)
            }
        }
    }

    /// A task that is new in a study was due before the user had it, so it isn't stored. This stays the same when the old data is gone.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newTaskOfAStudyDoesNotComeBack() async throws {
        let directory = makeDirectory()
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        for start in 0..<4 {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            if start == 0 {
                try device.createOldTask(since: -9, .daily(hour: 9, minute: 0, startingAt: Device.date(-9)))
                // The old scheduler has got this one only today, so the user has never seen it.
                try device.createOldTask("walk", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(-9)))
                try device.old.context.save()
            }
            var tasks = [
                TaskDefinition("bp", .daily(at: "09:00", starting: .on(device.today.adding(days: -9)))),
                TaskDefinition("walk", .daily(at: "09:00", starting: .on(device.today.adding(days: -9)))),
                TaskDefinition("survey", .once(on: device.today.adding(days: -5), at: "09:00"))
            ]
            for index in tasks.indices {
                tasks[index].earliestDay = device.today.adding(days: -9)
                tasks[index].appliesFromEarliestDay = true
            }
            for _ in 0..<2 {
                #expect(try await device.migration.setTasks(tasks, of: .main, revision: 1) == .done)
                #expect(device.newOccurrences.filter { !$0.hasPrefix("bp") } == ["walk 0 09:00"])
                #expect(device.newOccurrences.count == 11)
            }
            #expect(try device.old.queryAllTasks().isEmpty == (start > 0))
        }
    }

    /// `StudyManager` has got a survey on the day on which the others have moved. It was due before that, and the migration only sees it on the next day.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [-1, -3])
    func surveyThatWasNewWhenTheOthersMoved(createdOn day: Int) async throws {
        let device = Device()
        try device.old.updateMovedTasks { $0.insert("bp", MovedTasks.Move(newID: "bp", set: Device.set, date: Device.date(-1, hour: 13))) }
        try device.createOldTask("survey", since: day, .once(at: Device.date(-5, hour: 9)))
        var tasks = [TaskDefinition("bp", .daily(at: "09:00")), TaskDefinition("survey", .once(on: device.today.adding(days: -5), at: "09:00"))]
        for index in tasks.indices {
            tasks[index].earliestDay = device.today.adding(days: -9)
            tasks[index].appliesFromEarliestDay = true
        }
        #expect(try await device.migration.setTasks(tasks, of: .main, revision: 1) == .done)
        // If the user already had it before, it stays open.
        #expect(device.newOccurrences.filter { $0.hasPrefix("survey") } == (day == -1 ? [] : ["survey -5 09:00"]))
    }

    /// The scheduler tries again by itself if the server has refused only one of the tasks. The old scheduler never had any of them.
    ///
    /// - Parameter hasStartedOver: Then it only has the tasks of the enrollment before.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func taskOfAStudyThatIsRefusedOnceKeepsItsFirstDay(hasStartedOver: Bool) async throws {
        let server = TestServer()
        await server.refuse { change in
            guard case .create(let version) = change else {
                return false
            }
            return version.identifier?.first?.value?.value?.string == "survey"
        }
        let backend = await ManualServerBackend(server: server)
        let device = Device(backend)
        let start = device.today.adding(days: -3)
        if hasStartedOver {
            try device.createOldTask(since: -60, .daily(hour: 9, minute: 0, startingAt: Device.date(-60)))
        }
        var tasks = [TaskDefinition("bp", .daily(at: "09:00", starting: .on(start))), TaskDefinition("survey", .once(on: start, at: "09:00"))]
        for index in tasks.indices {
            tasks[index].earliestDay = start
            tasks[index].appliesFromEarliestDay = true
        }
        _ = try await device.migration.setTasks(
            tasks,
            of: .main,
            revision: 1,
            run: 1,
            renamed: [:],
            of: hasStartedOver ? MovingEnrollment(idPrefix: "", number: 2, start: start) : nil,
            afterEnding: [],
            preparation: nil
        )
        #expect(device.newOccurrences.count == 5)
        await backend.send()
        await server.refuse(nil)
        await eventually {
            await backend.send()
            return device.new.pendingChanges.isEmpty && device.newOccurrences.count == 5
        }
        #expect(device.newOccurrences.contains("survey -3 09:00"))
    }

    /// The record of moved tasks couldn't be read for a while, so the old scheduler has shown a task again that was finished already.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionOfAFinishedTask() async throws {
        let device = try makeDeviceWithTwoTasks(OnDeviceSchedulerBackend(persistence: .inMemory))
        try device.old.updateMovedTasks { movedTasks in
            for id in ["bp", "walk"] {
                movedTasks.insert(id, MovedTasks.Move(newID: id, set: Device.set, date: .now))
                movedTasks.delete(id, lastDoneAt: .now)
            }
        }
        #expect(try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1) == .done)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
        // A screen can show the tasks now, so they are only deleted at the next start.
        #expect(try device.old.queryAllTasks().count == 2)
    }

    /// The study gives a schedule another component, which changes its old id. What the user has done right before that still counts.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionOfATaskThatHasAnotherOldIDSince() async throws {
        // The app can also learn about the change while the old screen is still open.
        let device = Device()
        try device.createOldTask("a.bp", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
        let event = try #require(try device.old.queryEvents(for: Device.date(0)..<Device.date(1)).first)
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")), renamed: ["a.bp": "bp"])
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")), renamed: ["b.bp": "bp"], revision: 2)
        try event.complete(ignoreCompletionPolicy: true)
        await eventually { device.newOccurrences == ["bp 0 09:00 done"] }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionOfATaskThatHasAnotherOldIDAtTheNextStart() async throws {
        let directory = makeDirectory()
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            try device.createOldTask("a.bp", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
            let event = try #require(try device.old.queryEvents(for: Device.date(0)..<Device.date(1)).first)
            try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")), renamed: ["a.bp": "bp"])
            device.new.disconnect()
            try event.complete(ignoreCompletionPolicy: true)
            try device.old.context.save()
        }
        let device = Device(backend, persistence: .onDisk(directory: directory))
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")), renamed: ["b.bp": "bp"], revision: 2)
        #expect(device.newOccurrences == ["bp 0 09:00 done"])
    }

    /// The study has replaced a task that had moved. The old scheduler learns this first, and creates the new one with a past.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func taskThatReplacesAMovedOne(hasStartedOver: Bool) async throws {
        let device = Device()
        let start = hasStartedOver ? device.today.adding(days: -9) : nil
        // It can have moved on the day on which the user has started over.
        let move = MovedTasks.Move(newID: "removed", set: Device.set, enrollment: hasStartedOver ? 2 : 1, date: Device.date(-9, hour: 8))
        try device.old.updateMovedTasks { $0.insert("removed", move) }
        try device.createOldTask("walk", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(-9)))
        var task = TaskDefinition("walk", .daily(at: "09:00", starting: .on(device.today.adding(days: -9))))
        task.earliestDay = device.today.adding(days: -9)
        task.appliesFromEarliestDay = true
        #expect(try await device.migration.setTasks(
            [task],
            of: .main,
            revision: 1,
            run: 1,
            renamed: [:],
            of: MovingEnrollment(idPrefix: "", number: hasStartedOver ? 2 : 1, start: start),
            afterEnding: [],
            preparation: nil
        ) == .done)
        #expect(device.newOccurrences == ["walk 0 09:00"])
    }

    /// The app passes a task for the wrong set by mistake. It has already moved to another one, so the old scheduler must not show it again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatHasMovedToAnotherSet() async throws {
        let device = Device()
        try device.createOldTask(since: -1, .daily(hour: 9, minute: 0, startingAt: Device.date(-1)))
        try device.completeOldEvents(on: -1)
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        #expect(device.newOccurrences == ["bp -1 09:00 done", "bp 0 09:00"])
        try await device.migration.setTasks([TaskDefinition("bp", .daily(at: "09:00"))], of: .init("https://example.org/other"), revision: 1)
        #expect(device.new.issues.count == 1)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "bp 0 09:00"])
        #expect(try device.oldEvents.isEmpty)
    }

    /// The user has started over, and the server refuses the new task. The one from before was deleted long ago, but the old scheduler has a new one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedTaskIsNotDeletedAfterStartingOver() async throws {
        let directory = makeDirectory()
        let server = TestServer()
        await server.refuse { if case .create = $0 { true } else { false } }
        let backend = await ManualServerBackend(server: server)
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            try device.old.updateMovedTasks { movedTasks in
                movedTasks.insert("bp", MovedTasks.Move(newID: "bp-1", set: Device.set, date: Device.date(-9)))
                movedTasks.delete("bp", lastDoneAt: .now)
            }
            device.new.disconnect()
        }
        let device = Device(backend, persistence: .onDisk(directory: directory))
        #expect(device.old.tasksMovedBeforeStart == ["bp"])
        try device.createOldTask(since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
        _ = try await device.migration.setTasks(
            [TaskDefinition("bp-2", .daily(at: "09:00"))],
            of: .main,
            revision: 1,
            run: 2,
            renamed: ["bp": "bp-2"],
            of: MovingEnrollment(idPrefix: "", number: 2, start: device.today),
            afterEnding: [],
            preparation: nil
        )
        try await eventually {
            await backend.send()
            return try device.oldEvents == ["bp 0 09:00"]
        }
        #expect(try device.old.queryAllTasks().count == 1)
    }

    /// What the old scheduler has belongs to the enrollment before, so it says nothing about the new one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func tasksAfterStartingOverCountFromThatDay(hasMovedBefore: Bool) async throws {
        let device = Device()
        try device.createOldTask(since: -60, .daily(interval: 14, hour: 9, minute: 0, startingAt: Device.date(-60)))
        if hasMovedBefore {
            #expect(try await device.migrate(TaskDefinition("bp-1", .daily(every: 14, at: "09:00")), renamed: ["bp": "bp-1"]) == .done)
        }
        let start = device.today.adding(days: -10)
        // This device has only just learned that the user has started over. A task of the last enrollment has moved since, which the study doesn't have any more.
        // The user has even started over twice on that day.
        try device.old.updateMovedTasks { movedTasks in
            movedTasks.insert("removed", MovedTasks.Move(newID: "removed-1", set: Device.set, date: Device.date(-1)))
            movedTasks.insert("other", MovedTasks.Move(newID: "other-2", set: Device.set, enrollment: 2, date: Device.date(-10, hour: 8)))
        }
        var tasks = [TaskDefinition("bp-2", .daily(every: 7, at: "09:00", starting: .on(start))), TaskDefinition("survey", .once(on: start, at: "09:00"))]
        for index in tasks.indices {
            tasks[index].earliestDay = start
            tasks[index].appliesFromEarliestDay = true
        }
        #expect(try await device.migration.setTasks(
            tasks,
            of: .main,
            revision: 1,
            run: 2,
            renamed: ["bp": "bp-2"],
            of: MovingEnrollment(idPrefix: "bp", number: 3, start: start),
            afterEnding: [],
            preparation: nil
        ) == .done)
        #expect(device.newOccurrences.filter { !$0.hasPrefix("bp-1") } == ["bp-2 -10 09:00", "survey -10 09:00", "bp-2 -3 09:00"])
        #expect(try device.oldEvents.isEmpty)
    }

    /// An app that lets different people sign in deletes the data when someone signs out.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletingTheOldData() async throws {
        let device = try makeDeviceWithTwoTasks(OnDeviceSchedulerBackend(subject: "Patient/a", persistence: .inMemory))
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        #expect(try device.migration.unimportedOutcomes().map(\.task.id) == ["walk"])
        try device.migration.deleteEarlierData()
        #expect(try device.old.queryAllTasks().isEmpty)
        #expect(try device.old.queryAllOutcomes().isEmpty)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "bp 0 09:00"])

        try await device.new.connect(to: OnDeviceSchedulerBackend(subject: "Patient/b", persistence: .inMemory))
        // The app still registers the task there, but it stays hidden.
        try device.createOldTask("bp", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
        #expect(try device.oldEvents.isEmpty)
        try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 2)
        #expect(device.newOccurrences == ["bp 0 09:00", "walk 0 09:00"])
    }

    // MARK: Problems

    /// The task isn't in the new scheduler then, so the user needs the old one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatTheServerRefusesStaysInTheOldScheduler() async throws {
        let server = TestServer()
        await server.refuse { if case .create = $0 { true } else { false } }
        let backend = await ManualServerBackend(server: server)
        let device = try makeDeviceWithTwoTasks(backend)
        try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1)
        try await eventually {
            await backend.send()
            return try device.oldEvents.count == 4 && !device.new.issues.isEmpty
        }

        await server.refuse(nil)
        let other = await ManualServerBackend(server: server)
        try await device.new.connect(to: other)
        try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1)
        #expect(try device.oldEvents.isEmpty)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
    }

    /// The task had already moved when the server refused it for the first time.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatIsRefusedOnceKeepsItsRhythm() async throws {
        let server = TestServer()
        await server.refuse { if case .create = $0 { true } else { false } }
        let backend = await ManualServerBackend(server: server)
        let device = Device(backend)
        try device.createOldTask(since: -9, .daily(interval: 2, hour: 9, minute: 0, startingAt: Device.date(-9)))
        let events = try device.oldEvents
        try await device.migrate(TaskDefinition("bp", .daily(every: 2, at: "09:00")))
        #expect(try device.oldEvents.isEmpty)
        await backend.send()
        await server.refuse(nil)
        await eventually {
            await backend.send()
            return device.new.pendingChanges.isEmpty && !device.newOccurrences.isEmpty
        }
        #expect(device.newOccurrences == events)
        #expect(try device.oldEvents.isEmpty)
    }

    /// The old ids of a call that has failed must not be used for a completion that comes later.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func rejectedRegistrationHasNoEffect() async throws {
        let device = try makeDeviceWithTwoTasks(OnDeviceSchedulerBackend(persistence: .inMemory))
        let event = try #require(try device.old.queryEvents(for: Device.date(0)..<Device.date(1)).first { $0.task.id == "bp" })
        try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1)
        await #expect(throws: FHIRScheduler.InvalidTaskSet.self) {
            try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1, run: 0, renamed: ["bp": "walk"])
        }
        try event.complete(ignoreCompletionPolicy: true)
        await eventually { device.newOccurrences.contains("bp 0 09:00 done") }
        #expect(device.newOccurrences.contains("walk 0 09:00"))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func goingBackToTheOldScheduler() async throws {
        let device = try makeDeviceWithTwoTasks(OnDeviceSchedulerBackend(persistence: .inMemory))
        let events = try device.oldEvents
        try await device.migration.setTasks(Self.bpAndWalk, of: .main, revision: 1)
        #expect(try device.oldEvents.isEmpty)
        try device.old.showMovedTasksAgain()
        #expect(try Set(device.oldEvents) == Set(events))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func continuesAfterTheAppWasStartedAgain() async throws {
        // The old scheduler can still use it after this test.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            try device.createOldTask(since: -1, .daily(hour: 9, minute: 0, startingAt: Device.date(-1)))
            try device.completeOldEvents(on: -1)
            try device.old.context.save()
            try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        }
        let device = Device(backend, persistence: .onDisk(directory: directory))
        #expect(try device.oldEvents.isEmpty)
        #expect(try device.old.queryAllOutcomes().count == 1)
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        #expect(device.newOccurrences == ["bp -1 09:00 done", "bp 0 09:00"])
    }

    // MARK: Time zones

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [("Asia/Tokyo", 0), ("America/Los_Angeles", 0), ("Asia/Tokyo", -1), ("America/Los_Angeles", -17), ("Asia/Tokyo", -23)])
    func timesAreConvertedInTheTimeZoneOfTheTask(timeZone: String, hoursOfTheDevice: Int) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: timeZone))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 9, second: 3)))
        let schedule = Schedule(startingAt: start, recurrence: .daily(calendar: calendar))
        #expect(EventTimes(schedule).date(of: start) == "2026-03-08")
        #expect(EventTimes(schedule).time(of: start) == "09:00:03")
        // The device was in another time zone when it calculated the midnight.
        let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8))).addingTimeInterval(TimeInterval(hoursOfTheDevice * 3600))
        let wholeDay = EventTimes(try Device.wholeDays(startingAt: calendar.startOfDay(for: start), .daily(calendar: calendar)))
        #expect(wholeDay.date(of: midnight) == "2026-03-08")
        #expect(wholeDay.time(of: midnight) == nil)
    }
}
