//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Grove
@_spi(TestingSupport) @_spi(APISupport) @_spi(Internal) @testable import GroveScheduler
import GroveTesting
import Testing
import UserNotifications


/// Tests that a scheduler doesn't show tasks any more that have moved to another one, and keeps their data.
@Suite
@MainActor
struct MovedTasksTests {
    private let range = Date.yesterday..<Date.tomorrow

    private func makeScheduler(_ persistence: Scheduler.PersistenceConfiguration = .inMemory) throws -> Scheduler {
        let scheduler = Scheduler(persistence: persistence)
        withDependencyResolution {
            scheduler
        }
        return scheduler
    }

    private func createTask(_ id: String, in scheduler: Scheduler) throws -> GroveScheduler.Task {
        try scheduler.createOrUpdateTask(
            id: id,
            title: "Title",
            instructions: "Instructions",
            schedule: .daily(hour: 0, minute: 0, startingAt: .yesterday)
        ).task
    }

    /// Creates a directory for the scheduler's data. The scheduler can still use it after the test, so it isn't deleted.
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test
    func movedTasksHaveNoEvents() throws {
        let scheduler = try makeScheduler()
        let moved = try createTask("moved", in: scheduler)
        let other = try createTask("other", in: scheduler)
        for event in try scheduler.queryEvents(for: range) {
            try event.complete(ignoreCompletionPolicy: true)
        }
        #expect(try scheduler.queryEvents(for: range).count == 4)
        let anchor = try scheduler.queryEventsAnchor(for: range)

        var numberOfChanges = 0
        let subscription = scheduler.movedTasksDidChange.sink { numberOfChanges += 1 }
        defer {
            subscription.cancel()
        }
        try scheduler.updateMovedTasks { $0.insert("moved") }
        #expect(numberOfChanges == 1)
        #expect(try scheduler.queryEvents(for: range).map(\.task.id) == ["other", "other"])
        #expect(try scheduler.queryEvents(for: range, predicate: #Predicate { $0.id == "moved" }).isEmpty)
        #expect(try scheduler.queryEvents(for: moved, in: range).isEmpty)
        #expect(try scheduler.queryEvents(forTaskWithId: "moved", in: range).isEmpty)
        #expect(try scheduler.queryEvents(for: other, in: range).count == 2)
        // `EventQuery` compares it to find out whether something has changed.
        #expect(try scheduler.queryEventsAnchor(for: range).isStrictSubset(of: anchor))
        // The data is still there.
        #expect(try scheduler.queryTasks(for: range).count == 2)
        #expect(try scheduler.queryAllOutcomes().count == 4)

        try scheduler.userDidSignIn("Patient/x")
        #expect(numberOfChanges == 1)
        try scheduler.showMovedTasksAgain()
        #expect(numberOfChanges == 2)
        #expect(try scheduler.queryEvents(for: range).count == 4)
    }

    @Test
    func movedTasksHaveNoNotifications() async throws {
        let scheduler = Scheduler(persistence: .inMemory)
        let notifications = SchedulerNotifications()
        withDependencyResolution {
            notifications
            scheduler
        }
        // Creating them through the scheduler would start a real rebuild of the notifications.
        let tasks = ["moved", "other"].map { id in
            GroveScheduler.Task(
                id: id,
                title: "Title",
                instructions: "",
                category: nil,
                schedule: .once(at: .now.addingTimeInterval(60 * 60)),
                completionPolicy: .sameDay,
                scheduleNotifications: true,
                notificationTime: nil,
                notificationThread: .global,
                tags: [],
                effectiveFrom: .now
            )
        }
        try tasks.forEach(scheduler.context.insert)
        try scheduler.updateMovedTasks { $0.insert("moved") }
        #expect(try scheduler.hasTasksWithNotifications(for: .now...))
        var requests: [UNNotificationRequest] = []
        let now = Date.now
        _ = try await notifications.addNotificationRequests(for: tasks, using: scheduler, in: now..<now.addingTimeInterval(24 * 60 * 60), limit: 30) {
            requests.append($0)
        }
        #expect(requests.map { SchedulerNotifications.taskId(fromUserInfo: $0.content.userInfo) } == ["other"])
        try scheduler.updateMovedTasks { $0.insert("other") }
        #expect(try !scheduler.hasTasksWithNotifications(for: .now...))
    }

    @Test
    func movedTasksAreRememberedOnDisk() throws {
        let directory = try makeDirectory()
        let file = directory.appending(component: "moved-tasks.json")
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        #expect(scheduler.movedTasks == MovedTasks())
        try scheduler.updateMovedTasks { _ in }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try scheduler.updateMovedTasks { $0.insert("moved") }
        try scheduler.userDidSignIn("Patient/x")
        #expect(try MovedTasks(in: directory) == scheduler.movedTasks)
        #expect(try makeScheduler(.onDisk(directory: directory)).movedTasks == scheduler.movedTasks)
    }

    /// Creates a task with an event yesterday, and one today.
    private func createEvents(in scheduler: Scheduler) throws -> [Event] {
        _ = try createTask("task", in: scheduler)
        return try scheduler.queryEvents(for: range)
    }

    @Test
    func outcomesBelongToTheUserWhoWasSignedIn() throws {
        let scheduler = try makeScheduler()
        for id in ["first", "second"] {
            _ = try createTask(id, in: scheduler)
        }
        let events = try scheduler.queryEvents(for: range)
        var outcomes: [Outcome] = []
        for (event, user) in zip(events, ["a", "b", "a", "a"]) {
            try scheduler.userDidSignIn(user)
            outcomes.append(try event.complete(ignoreCompletionPolicy: true))
        }
        #expect(scheduler.movedTasks.users.map(\.id) == ["a", "b", "a"])
        #expect(outcomes.map { scheduler.isOutcome($0, of: "a") } == [true, false, true, true])
        #expect(outcomes.map { scheduler.isOutcome($0, of: "b") } == [false, true, false, false])

        // The tasks have to stay as long as there are outcomes of someone else.
        try scheduler.deleteData(of: "a")
        #expect(try scheduler.queryAllOutcomes().map(\.id) == [outcomes[1].id])
        #expect(try scheduler.queryAllTasks().count == 2)
        try scheduler.deleteData(of: "b")
        #expect(try scheduler.queryAllOutcomes().isEmpty)
        #expect(try scheduler.queryAllTasks().isEmpty)
        #expect(scheduler.movedTasks.users.isEmpty)
    }

    /// Swift treats both ways to write "é" as equal, but a server can use them for two users.
    @Test
    func usersAreComparedCharacterByCharacter() throws {
        let scheduler = try makeScheduler()
        let outcome = try createEvents(in: scheduler)[0].complete(ignoreCompletionPolicy: true)
        try scheduler.userDidSignIn("caf\u{E9}")
        try scheduler.userDidSignIn("cafe\u{301}")
        #expect(scheduler.movedTasks.users.count == 2)
        #expect(scheduler.isOutcome(outcome, of: "caf\u{E9}"))
        #expect(!scheduler.isOutcome(outcome, of: "cafe\u{301}"))
    }

    @Test
    func tasksThatHadMovedBeforeAUserSignedIn() throws {
        let scheduler = try makeScheduler()
        try scheduler.userDidSignIn("a")
        try scheduler.updateMovedTasks { $0.insert("first") }
        try scheduler.userDidSignIn("b")
        try scheduler.updateMovedTasks { movedTasks in
            movedTasks.insert("first")
            movedTasks.insert("second")
        }
        try scheduler.userDidSignIn("a")
        func hadMoved(_ user: String) -> [Bool] {
            ["first", "second", "third"].map { scheduler.movedTasks.hadMoved($0, beforeSignInOf: user) }
        }
        #expect(hadMoved("a") == [false, false, false])
        #expect(hadMoved("b") == [true, false, false])
        #expect(hadMoved("c") == [true, true, false])
        try scheduler.deleteData(of: nil)
        try scheduler.userDidSignIn("a")
        #expect(hadMoved("a") == [true, true, false])
    }

    /// The first user would lose their data to the second one otherwise.
    @Test
    func signInThatCannotBeStoredIsStoredLater() throws {
        let directory = try makeDirectory()
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        let events = try createEvents(in: scheduler)
        let first = try events[0].complete(ignoreCompletionPolicy: true)
        let file = directory.appending(component: "moved-tasks.json")
        try FileManager.default.createDirectory(at: file.appending(component: "folder"), withIntermediateDirectories: true)
        for user in ["a", "a", "b"] {
            #expect(throws: (any Error).self) {
                try scheduler.userDidSignIn(user)
            }
        }
        let second = try events[1].complete(ignoreCompletionPolicy: true)
        try FileManager.default.removeItem(at: file)

        // If the app is closed before that, the first outcome has its owner already, although the second user is now the first one in the record.
        let restarted = try makeScheduler(.onDisk(directory: directory))
        try restarted.userDidSignIn("b")
        let restored = try #require(try restarted.queryAllOutcomes().first { $0.id == first.id })
        #expect(restarted.isOutcome(restored, of: "a"))
        #expect(!restarted.isOutcome(restored, of: "b"))
        try FileManager.default.removeItem(at: file)

        try scheduler.userDidSignIn("b")
        #expect(scheduler.movedTasks.users.map(\.id) == ["a", "b"])
        #expect(scheduler.isOutcome(first, of: "a"))
        #expect(scheduler.isOutcome(second, of: "b"))
    }

    /// The app can be launched while the device is locked. What it can't read then must neither be overwritten nor count as if there was nothing.
    @Test
    func recordThatCannotBeReadIsKept() throws {
        let directory = try makeDirectory()
        let file = directory.appending(component: "moved-tasks.json")
        let record = try makeScheduler(.onDisk(directory: directory))
        try record.updateMovedTasks { $0.insert("moved") }
        try record.userDidSignIn("a")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        #expect(throws: (any Error).self) {
            try scheduler.userDidSignIn("b")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try scheduler.userDidSignIn("b")
        #expect(scheduler.movedTasks.ids == ["moved"])
        #expect(scheduler.movedTasks.users.map(\.id) == ["a", "b"])
    }

    /// Without the record, it isn't known whose data the scheduler contains.
    @Test
    func nobodyGetsTheDataIfTheRecordIsDamaged() throws {
        let directory = try makeDirectory()
        try Data("{".utf8).write(to: directory.appending(component: "moved-tasks.json"))
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        let events = try createEvents(in: scheduler)
        let earlier = try events[0].complete(ignoreCompletionPolicy: true)
        try scheduler.userDidSignIn("a")
        let later = try events[1].complete(ignoreCompletionPolicy: true)
        #expect(!scheduler.isOutcome(earlier, of: "a"))
        #expect(scheduler.isOutcome(later, of: "a"))
    }

    @Test
    func nothingMovesIfItCannotBeStored() throws {
        let directory = try makeDirectory()
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        // A folder can't be replaced by a file.
        let file = directory.appending(component: "moved-tasks.json")
        try FileManager.default.createDirectory(at: file.appending(component: "folder"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) {
            try scheduler.updateMovedTasks { $0.insert("moved") }
        }
        #expect(scheduler.movedTasks == MovedTasks())
    }
}
