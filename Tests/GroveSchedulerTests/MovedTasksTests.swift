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
        try scheduler.updateMovedTasks { $0.ids = ["moved"] }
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

        try scheduler.updateMovedTasks { $0.userDidSignIn("Patient/x") }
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
        try scheduler.updateMovedTasks { $0.ids = ["moved"] }
        #expect(try scheduler.hasTasksWithNotifications(for: .now...))
        var requests: [UNNotificationRequest] = []
        let now = Date.now
        _ = try await notifications.addNotificationRequests(for: tasks, using: scheduler, in: now..<now.addingTimeInterval(24 * 60 * 60), limit: 30) {
            requests.append($0)
        }
        #expect(requests.map { SchedulerNotifications.taskId(fromUserInfo: $0.content.userInfo) } == ["other"])
        try scheduler.updateMovedTasks { $0.ids = ["moved", "other"] }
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
        try scheduler.updateMovedTasks { movedTasks in
            movedTasks.ids = ["moved"]
            movedTasks.userDidSignIn("Patient/x")
        }
        #expect(try MovedTasks(in: directory) == scheduler.movedTasks)
        #expect(try makeScheduler(.onDisk(directory: directory)).movedTasks == scheduler.movedTasks)
    }

    @Test
    func dataBelongsToTheUserWhoWasSignedIn() {
        var movedTasks = MovedTasks()
        #expect(movedTasks.user(at: .now) == nil)
        let dates = [100, 200, 300].map { Date(timeIntervalSince1970: $0) }
        movedTasks.userDidSignIn("a", at: dates[0])
        movedTasks.userDidSignIn("a", at: dates[1])
        movedTasks.userDidSignIn("b", at: dates[1])
        movedTasks.userDidSignIn("a", at: dates[2])
        #expect(movedTasks.users.map(\.id) == ["a", "b", "a"])
        #expect(movedTasks.users.map(\.since) == [nil, dates[1], dates[2]])
        #expect([0, 150, 200, 299, 300].map { movedTasks.user(at: Date(timeIntervalSince1970: $0)) } == ["a", "a", "b", "b", "a"])
        movedTasks.removeUsers()
        movedTasks.userDidSignIn("b", at: dates[2])
        #expect(movedTasks.user(at: .distantPast) == "b")
    }

    /// The app can be launched while the device is locked. What it can't read then must neither be overwritten nor count as if there was nothing.
    @Test
    func recordThatCannotBeReadIsKept() throws {
        let directory = try makeDirectory()
        let file = directory.appending(component: "moved-tasks.json")
        let record = try makeScheduler(.onDisk(directory: directory))
        try record.updateMovedTasks { movedTasks in
            movedTasks.ids = ["moved"]
            movedTasks.userDidSignIn("a")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        #expect(throws: (any Error).self) {
            try scheduler.updateMovedTasks { $0.userDidSignIn("b") }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try scheduler.updateMovedTasks { $0.userDidSignIn("b") }
        #expect(scheduler.movedTasks.ids == ["moved"])
        #expect(scheduler.movedTasks.users.map(\.id) == ["a", "b"])
    }

    /// Without the record, it isn't known whose data the scheduler contains.
    @Test
    func nobodyGetsTheDataIfTheRecordIsDamaged() throws {
        let directory = try makeDirectory()
        try Data("{".utf8).write(to: directory.appending(component: "moved-tasks.json"))
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        try scheduler.updateMovedTasks { $0.userDidSignIn("a") }
        #expect(scheduler.movedTasks.user(at: .now.addingTimeInterval(-60)) != "a")
        #expect(scheduler.movedTasks.user(at: .now) == "a")
    }

    @Test
    func nothingMovesIfItCannotBeStored() throws {
        let directory = try makeDirectory()
        let scheduler = try makeScheduler(.onDisk(directory: directory))
        // A folder can't be replaced by a file.
        let file = directory.appending(component: "moved-tasks.json")
        try FileManager.default.createDirectory(at: file.appending(component: "folder"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) {
            try scheduler.updateMovedTasks { $0.ids = ["moved"] }
        }
        #expect(scheduler.movedTasks == MovedTasks())
    }
}
