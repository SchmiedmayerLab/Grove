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


@Suite(.timeLimit(.minutes(1)))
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

        await #expect(throws: InvalidTaskSet.self) {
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
        device.new.connect(to: InMemorySchedulerBackend())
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

    // MARK: Whose data it is

    /// A device on which someone has done both tasks yesterday, before the app contained the new scheduler.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func makeDeviceWithTwoTasks(_ backend: (any SchedulerBackend)?) throws -> Device {
        let device = Device(backend)
        for id in ["bp", "walk"] {
            try device.createOldTask(id, since: -1, .daily(hour: 9, minute: 0, startingAt: Device.date(-1)))
            try device.completeOldEvents(id, on: -1)
        }
        return device
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func dataNeverMovesToAnotherUser() async throws {
        let first = InMemorySchedulerBackend(subject: "Patient/a")
        let device = try makeDeviceWithTwoTasks(first)
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        #expect(device.newOccurrences == ["bp -1 09:00 done", "bp 0 09:00"])
        #expect(try device.migration.unimportedOutcomes().map(\.task.id) == ["walk"])

        device.new.connect(to: InMemorySchedulerBackend(subject: "Patient/b"))
        #expect(try device.migration.unimportedOutcomes().isEmpty)
        // "walk" is still in the old scheduler, which shows it to everyone. What this user does there belongs to them.
        try device.completeOldEvents("walk", on: 0)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 2)
        #expect(device.newOccurrences == ["bp 0 09:00", "walk 0 09:00 done"])

        device.new.connect(to: first)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 2)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
    }

    /// The first user belongs to the data as soon as they sign in, not only when their tasks have moved.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func dataStaysWithAUserWhoWasNeverOnline() async throws {
        let first = await SimulatedServerBackend(server: SimulatedServer(), isOnline: false)
        let device = try makeDeviceWithTwoTasks(first)
        #expect(try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1) == .waiting)
        device.new.disconnect()
        device.new.connect(to: InMemorySchedulerBackend(subject: "Patient/b"))
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1)
        #expect(device.newOccurrences == ["bp 0 09:00", "walk 0 09:00"])

        await first.setOnline(true)
        device.new.connect(to: first)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
    }

    /// `StudyManager` deletes the tasks of a study when the user leaves it, and creates them again for the next user.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nextUserCompletesSomethingBeforeTheirTasksMove() async throws {
        let device = try makeDeviceWithTwoTasks(InMemorySchedulerBackend(subject: "Patient/a"))
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        try device.old.deleteAllTasks()
        device.new.disconnect()

        device.new.connect(to: InMemorySchedulerBackend(subject: "Patient/b"))
        try device.createOldTask("walk", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
        try device.completeOldEvents("walk", on: 0)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 2)
        #expect(device.newOccurrences == ["bp 0 09:00", "walk 0 09:00 done"])
    }

    /// The first user has never completed anything, so only the old versions of the tasks are left.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nextUserDoesNotGetMissedOccurrencesOfTheLastOne() async throws {
        let device = Device(InMemorySchedulerBackend(subject: "Patient/a"))
        let tasks = [TaskDefinition("once", .once(at: "09:00")), TaskDefinition("bp", .daily(every: 2, at: "09:00"))]
        for id in ["bp", "bp-new"] {
            try device.createOldTask(id, since: -9, .daily(interval: 2, hour: 9, minute: 0, startingAt: Device.date(-9)))
        }
        for id in ["once", "once-new"] {
            try device.createOldTask(id, since: -9, .once(at: Device.date(-9, hour: 9)))
        }
        try await device.migration.register(tasks, as: Device.set, revision: 1)
        #expect(device.newOccurrences.count == 6)

        device.new.connect(to: InMemorySchedulerBackend(subject: "Patient/b"))
        let more = [TaskDefinition("once-new", .once(at: "09:00")), TaskDefinition("bp-new", .daily(every: 2, at: "09:00"))]
        try await device.migration.register(tasks + more, as: Device.set, revision: 2)
        // "bp" is new for this user, so it counts from today. The old scheduler still showed "bp-new" to them, which is due tomorrow.
        #expect(device.newOccurrences == ["bp 0 09:00", "once 0 09:00", "once-new 0 09:00"])
        let tomorrow = device.today.adding(days: 1)
        #expect(device.new.occurrences(on: tomorrow).map(\.id.task.value) == ["bp-new"])
    }

    /// The first user has never reached the server, so their tasks are still in the old scheduler when they come back.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func firstUserKeepsTheirRhythmIfTheTaskHasMovedForSomeoneElse() async throws {
        let first = await SimulatedServerBackend(server: SimulatedServer(), isOnline: false)
        let device = Device(first)
        try device.createOldTask(since: -9, .daily(interval: 2, hour: 9, minute: 0, startingAt: Device.date(-9)))
        let events = try device.oldEvents
        let task = TaskDefinition("bp", .daily(every: 2, at: "09:00"))
        #expect(try await device.migrate(task) == .waiting)
        device.new.connect(to: InMemorySchedulerBackend(subject: "Patient/b"))
        try await device.migrate(task)

        await first.setOnline(true)
        device.new.connect(to: first)
        try await device.migrate(task)
        #expect(device.newOccurrences == events)
    }

    /// The app sets the date, but the old task was created before this user signed in.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func taskThatWasDueOnceForSomeoneElse(isCreatedAgain: Bool) async throws {
        let device = Device(InMemorySchedulerBackend(subject: "Patient/a"))
        try device.createOldTask("survey", since: -9, .once(at: Device.date(-2, hour: 9)))
        device.new.connect(to: InMemorySchedulerBackend(subject: "Patient/b"))
        if isCreatedAgain {
            // As `StudyManager` does it when someone joins a study.
            try device.old.deleteAllVersions(ofTask: "survey")
            try device.createOldTask("survey", since: 0, .once(at: Device.date(-2, hour: 9)))
        }
        try await device.migrate(TaskDefinition("survey", .once(on: device.today.adding(days: -2), at: "09:00")))
        #expect(device.newOccurrences == (isCreatedAgain ? ["survey -2 09:00"] : []))
    }

    /// The next user must not delete what the last one can still get when they sign in again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func signingOutKeepsTheDataOfOtherUsers() async throws {
        let first = InMemorySchedulerBackend(subject: "Patient/a")
        let device = try makeDeviceWithTwoTasks(first)
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        device.new.connect(to: InMemorySchedulerBackend(subject: "Patient/b"))
        try device.completeOldEvents("walk", on: 0)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 2)
        #expect(try device.migration.unimportedOutcomes().isEmpty)
        try device.migration.deleteEarlierData()
        #expect(try device.old.queryAllOutcomes().count == 2)

        device.new.connect(to: first)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 2)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
        #expect(try device.migration.unimportedOutcomes().isEmpty)
        // If nobody is signed in, everything goes.
        device.new.disconnect()
        try device.migration.deleteEarlierData()
        #expect(try device.old.queryAllTasks().isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deletingTheOldData() async throws {
        let device = try makeDeviceWithTwoTasks(InMemorySchedulerBackend(subject: "Patient/a"))
        try await device.migrate(TaskDefinition("bp", .daily(at: "09:00")))
        try device.migration.deleteEarlierData()
        #expect(try device.old.queryAllTasks().isEmpty)
        #expect(try device.old.queryAllOutcomes().isEmpty)
        #expect(device.old.movedTasks.users.isEmpty)

        device.new.connect(to: InMemorySchedulerBackend(subject: "Patient/b"))
        #expect(device.old.movedTasks.users.map(\.id) == ["Patient/b"])
        // The app still registers the task there, but it stays hidden.
        try device.createOldTask("bp", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
        #expect(try device.oldEvents.isEmpty)
    }

    // MARK: Problems

    /// The task isn't in the new scheduler then, so the user needs the old one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatTheServerRefusesStaysInTheOldScheduler() async throws {
        let server = SimulatedServer()
        await server.refuse { if case .create = $0 { true } else { false } }
        let backend = await SimulatedServerBackend(server: server, isOnline: true)
        let device = try makeDeviceWithTwoTasks(backend)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1)
        try await eventually {
            await backend.send()
            return try device.oldEvents.count == 4 && !device.new.issues.isEmpty
        }

        await server.refuse(nil)
        let other = await SimulatedServerBackend(server: server, isOnline: true)
        device.new.connect(to: other)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1)
        #expect(try device.oldEvents.isEmpty)
        #expect(device.newOccurrences == ["bp -1 09:00 done", "walk -1 09:00 done", "bp 0 09:00", "walk 0 09:00"])
    }

    /// The task had already moved when the server refused it for the first time.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatIsRefusedOnceKeepsItsRhythm() async throws {
        let server = SimulatedServer()
        await server.refuse { if case .create = $0 { true } else { false } }
        let backend = await SimulatedServerBackend(server: server, isOnline: true)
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
        let device = try makeDeviceWithTwoTasks(InMemorySchedulerBackend())
        let event = try #require(try device.old.queryEvents(for: Device.date(0)..<Device.date(1)).first { $0.task.id == "bp" })
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1)
        await #expect(throws: InvalidTaskSet.self) {
            try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1, run: 0, renamed: ["bp": "walk"])
        }
        try event.complete(ignoreCompletionPolicy: true)
        await eventually { device.newOccurrences.contains("bp 0 09:00 done") }
        #expect(device.newOccurrences.contains("walk 0 09:00"))
    }

    /// The old scheduler would show this user what the last one did.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedTaskStaysHiddenIfItHasMovedForSomeoneElse() async throws {
        let device = try makeDeviceWithTwoTasks(InMemorySchedulerBackend(subject: "Patient/a"))
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1)
        let server = SimulatedServer()
        await server.refuse { if case .create = $0 { true } else { false } }
        let backend = await SimulatedServerBackend(server: server, isOnline: true)
        device.new.connect(to: backend)
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1)
        await eventually {
            await backend.send()
            return !device.new.issues.isEmpty && device.newOccurrences.isEmpty
        }
        // This waits for the import that runs after the last refusal.
        await device.new.refresh()
        #expect(try device.oldEvents.isEmpty)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func goingBackToTheOldScheduler() async throws {
        let device = try makeDeviceWithTwoTasks(InMemorySchedulerBackend())
        let events = try device.oldEvents
        try await device.migration.register(Self.bpAndWalk, as: Device.set, revision: 1)
        #expect(try device.oldEvents.isEmpty)
        try device.old.showMovedTasksAgain()
        #expect(try Set(device.oldEvents) == Set(events))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func continuesAfterTheAppWasStartedAgain() async throws {
        // The old scheduler can still use it after this test.
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        let backend = InMemorySchedulerBackend()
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

    /// The rule can contain a time, although the event takes the whole day. The task is due on two days in a row, so only one date is right.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: ["America/Los_Angeles", "Europe/Berlin", "Asia/Bangkok", "Asia/Tokyo", "Pacific/Honolulu"])
    func wholeDayWithATimeInItsRule(currentTimeZone: String) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let weekdays: [Calendar.RecurrenceRule.Weekday] = [.every(.monday), .every(.tuesday)]
        let recurrence = Calendar.RecurrenceRule.weekly(calendar: calendar, weekdays: weekdays, hours: [9], minutes: [0], seconds: [0])
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 9)))
        let times = EventTimes(try Device.wholeDays(startingAt: calendar.startOfDay(for: start), recurrence))
        // The old scheduler moves the event back to midnight where the device is.
        var current = Calendar(identifier: .gregorian)
        current.timeZone = try #require(TimeZone(identifier: currentTimeZone))
        #expect(times.date(of: current.startOfDay(for: start)) == "2026-06-01")
        #expect(times.date(of: current.startOfDay(for: start.addingTimeInterval(86_400))) == "2026-06-02")
        #expect(times.firstDate == "2026-06-01")
    }

    /// The old scheduler takes what the rule doesn't contain, such as the weekday or the time, from midnight where the device is. That can be the day before.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [-10, -6, 0, 6, 10], [false, true])
    func wholeDayWithAnIncompleteRule(hoursAhead: Int, isMonthly: Bool) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let recurrence = isMonthly
            ? Calendar.RecurrenceRule.monthly(calendar: calendar, daysOfTheMonth: [1])
            : .weekly(calendar: calendar, hours: [20], minutes: [0], seconds: [0])
        // This is a Monday.
        let start = TimeZone.gmt.start(of: "2026-06-01")
        let times = EventTimes(try Device.wholeDays(startingAt: start, recurrence))

        // What the old scheduler does on a device in the other time zone.
        var current = Calendar(identifier: .gregorian)
        current.timeZone = try #require(TimeZone(secondsFromGMT: hoursAhead * 3600))
        let events = recurrence.recurrences(of: current.startOfDay(for: start), in: start.addingTimeInterval(-86_400)..<start.addingTimeInterval(70 * 86_400))
        let expected: [LocalDate] = isMonthly ? ["2026-06-01", "2026-07-01", "2026-08-01"] : ["2026-06-01", "2026-06-08", "2026-06-15"]
        #expect(Array(events.map { times.date(of: current.startOfDay(for: $0)) }.prefix(3)) == expected)
    }

    /// The task was created on a device in another time zone than the one of its rule.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func wholeDayWithACalendarFromSomewhereElse() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let start = try #require(TimeZone(identifier: "Europe/Berlin")).start(of: "2026-03-08")
        let times = EventTimes(try Device.wholeDays(startingAt: start, .daily(calendar: calendar)))
        #expect(times.firstDate == "2026-03-08")
        #expect(times.date(of: start) == "2026-03-08")
    }

    /// The clocks change on this day, so noon isn't in the middle of it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nearestMidnightOnADayWithAClockChange() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let noon = berlin.date(of: "2026-03-29", at: "12:00")
        for (hours, date) in [(0, LocalDate("2026-03-29")), (1, "2026-03-30")] {
            let start = noon.addingTimeInterval(TimeInterval(hours * 3600))
            let times = EventTimes(try Device.wholeDays(startingAt: start, nil), currentTimeZone: berlin)
            #expect(times.firstDate == date)
            #expect(times.date(of: start) == date)
        }
    }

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
