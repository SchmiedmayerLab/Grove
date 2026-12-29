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


/// Tests that a scheduler doesn't show tasks any more that have moved to another one.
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
        try scheduler.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "new-moved", set: "set", date: .now)) }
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

        try scheduler.updateMovedTasks { $0.delete("moved", lastDoneAt: .now) }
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
        try scheduler.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "new-moved", set: "set", date: .now)) }
        #expect(try scheduler.hasTasksWithNotifications(for: .now...))
        var requests: [UNNotificationRequest] = []
        let now = Date.now
        _ = try await notifications.addNotificationRequests(for: tasks, using: scheduler, in: now..<now.addingTimeInterval(24 * 60 * 60), limit: 30) {
            requests.append($0)
        }
        #expect(requests.map { SchedulerNotifications.taskId(fromUserInfo: $0.content.userInfo) } == ["other"])
        try scheduler.updateMovedTasks { $0.insert("other", MovedTasks.Move(newID: "new-other", set: "set", date: .now)) }
        #expect(try !scheduler.hasTasksWithNotifications(for: .now...))
    }

    @Test
    func movedTasksAreRememberedOnDisk() throws {
        let directory = try makeDirectory()
        let file = directory.appending(component: "moved-tasks.json")
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        #expect(scheduler.movedTasks == MovedTasks())
        try scheduler.updateMovedTasks()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try scheduler.updateMovedTasks { movedTasks in
            movedTasks.insert("moved", MovedTasks.Move(newID: "new-moved", set: "set", date: .now))
            movedTasks.insert("deleted", MovedTasks.Move(newID: "new-deleted", set: "set", date: .now))
            movedTasks.delete("deleted", lastDoneAt: .distantPast)
        }
        #expect(try MovedTasks(in: directory) == scheduler.movedTasks)
        #expect(scheduler.movedTasks.ids == ["moved", "deleted"])
        #expect(scheduler.movedTasks.lastDeletedOutcomes == ["deleted": .distantPast])
        #expect(scheduler.tasksMovedBeforeStart.isEmpty)
        // Moving it again changes nothing, unless it has another id in the other scheduler now.
        let movedTasks = scheduler.movedTasks
        try scheduler.updateMovedTasks { $0.insert("deleted", MovedTasks.Move(newID: "new-deleted", set: "set", date: nil)) }
        #expect(scheduler.movedTasks == movedTasks)
        try scheduler.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "newer-moved", set: "set", date: nil)) }
        let hiddenSince = try #require(movedTasks.moves["moved"]?.hiddenSince)
        #expect(scheduler.movedTasks.moves["moved"] == MovedTasks.Move(newID: "newer-moved", set: "set", date: nil, hiddenSince: hiddenSince))
        // The app can register a task here only after it has moved.
        try scheduler.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "newer-moved", set: "set", date: .distantPast)) }
        #expect(scheduler.movedTasks.moves["moved"]?.date == .distantPast)
        // What to restore is only decided once, and enrollments are told apart by their numbers.
        let move = MovedTasks.Move(newID: "newer-moved", set: "set", date: nil, restoredEvents: [.now: MovedTasks.RestoredEvent(doneAt: .now)])
        try scheduler.updateMovedTasks { $0.insert("moved", move) }
        #expect(scheduler.movedTasks.moves["moved"]?.restoredEvents.isEmpty == true)
        try scheduler.updateMovedTasks { $0.restore(.distantPast, of: "moved", MovedTasks.RestoredEvent(doneAt: .now)) }
        #expect(scheduler.movedTasks.moves["moved"]?.restoredEvents.keys.contains(.distantPast) == true)
        let moveAfterStartingOver = MovedTasks.Move(
            newID: "newer-moved",
            set: "set",
            enrollment: 2,
            date: nil,
            hiddenSince: hiddenSince,
            restoredEvents: [.now: MovedTasks.RestoredEvent(doneAt: .now)]
        )
        try scheduler.updateMovedTasks { $0.insert("moved", moveAfterStartingOver) }
        #expect(scheduler.movedTasks.moves["moved"] == moveAfterStartingOver)
        // Neither another id nor a refusal brings back what was deleted.
        try scheduler.updateMovedTasks { $0.remove("deleted") }
        try scheduler.updateMovedTasks { $0.insert("deleted", MovedTasks.Move(newID: "newer-deleted", set: "set", date: nil)) }
        #expect(scheduler.movedTasks.lastDeletedOutcomes == ["deleted": .distantPast])

        let restarted = try makeScheduler(.onDisk(directory: directory))
        #expect(restarted.movedTasks == scheduler.movedTasks)
        #expect(restarted.tasksMovedBeforeStart == ["moved", "deleted"])
        // The scheduler shows the task again in between, so a screen can use it.
        try restarted.updateMovedTasks { $0.remove("moved") }
        try restarted.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "new-moved", set: "set", date: .now)) }
        #expect(restarted.tasksMovedBeforeStart == ["deleted"])
        try scheduler.showMovedTasksAgain()
        #expect(try MovedTasks(in: directory) == scheduler.movedTasks)
        #expect(scheduler.movedTasks.ids.isEmpty)
        #expect(scheduler.movedTasks.lastDeletedOutcomes == ["deleted": .distantPast])
    }

    @Test
    func deletingEverything() throws {
        let scheduler = try makeScheduler()
        for id in ["moved", "other"] {
            _ = try createTask(id, in: scheduler)
        }
        for event in try scheduler.queryEvents(for: range) {
            try event.complete(ignoreCompletionPolicy: true)
        }
        // Another version, which has to go too.
        _ = try scheduler.createOrUpdateTask(id: "moved", title: "New", instructions: "Instructions", schedule: .daily(hour: 1, minute: 0, startingAt: .today))
        try scheduler.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "new-moved", set: "set", date: .now)) }
        #expect(try scheduler.queryAllTasks().count == 3)
        try scheduler.updateMovedTasks { movedTasks in
            movedTasks.restore(.distantPast, of: "moved", MovedTasks.RestoredEvent(doneAt: .now, outcome: UUID()))
            movedTasks.delete("moved", lastDoneAt: .now)
        }
        try scheduler.deleteAllData()
        // The record doesn't say what the user has done any more either.
        #expect(scheduler.movedTasks.lastDeletedOutcomes.isEmpty)
        #expect(scheduler.movedTasks.moves["moved"]?.restoredEvents.isEmpty == true)
        #expect(try scheduler.queryAllTasks().isEmpty)
        #expect(try scheduler.queryAllOutcomes().isEmpty)
        // The app still registers the task here, but it stays hidden.
        _ = try createTask("moved", in: scheduler)
        #expect(try scheduler.queryEvents(for: range).isEmpty)
    }

    /// The app can be launched while the device is locked. What it can't read then must neither be overwritten nor count as if there was nothing.
    @Test
    func recordThatCannotBeReadIsKept() throws {
        let directory = try makeDirectory()
        let file = directory.appending(component: "moved-tasks.json")
        let record = try makeScheduler(.onDisk(directory: directory))
        try record.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "new-moved", set: "set", date: .now)) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        #expect(throws: (any Error).self) {
            try scheduler.updateMovedTasks { $0.insert("other", MovedTasks.Move(newID: "new-other", set: "set", date: .now)) }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(scheduler.movedTasks.ids.isEmpty)
        #expect(try scheduler.updateMovedTasks().ids == ["moved"])
        #expect(scheduler.movedTasks.ids == ["moved"])
    }

    /// The tasks move once more then, which changes nothing.
    @Test
    func damagedRecordIsReplaced() throws {
        let directory = try makeDirectory()
        try Data("{".utf8).write(to: directory.appending(component: "moved-tasks.json"))
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        #expect(scheduler.movedTasks.ids.isEmpty)
        #expect(scheduler.movedTasks.isIncomplete)
        try scheduler.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "new-moved", set: "set", date: .now)) }
        #expect(try MovedTasks(in: directory) == scheduler.movedTasks)
        #expect(scheduler.movedTasks.ids == ["moved"])
    }

    @Test
    func nothingMovesIfItCannotBeStored() throws {
        let directory = try makeDirectory()
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        // A folder can't be replaced by a file.
        let file = directory.appending(component: "moved-tasks.json")
        try FileManager.default.createDirectory(at: file.appending(component: "folder"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) {
            try scheduler.updateMovedTasks { $0.insert("moved", MovedTasks.Move(newID: "new-moved", set: "set", date: .now)) }
        }
        #expect(scheduler.movedTasks == MovedTasks())
    }
}
