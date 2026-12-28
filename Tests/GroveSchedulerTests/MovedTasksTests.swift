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

    /// Runs a test with a directory for the scheduler's data.
    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        try body(directory)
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

        try scheduler.updateMovedTasks { $0.owner = "Patient/x" }
        #expect(numberOfChanges == 1)
        try scheduler.updateMovedTasks { $0.ids = [] }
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
        try withDirectory { directory in
            let file = directory.appending(component: "moved-tasks.json")
            let scheduler = try makeScheduler(.onDisk(directory: directory))
            #expect(scheduler.movedTasks == MovedTasks())
            try scheduler.updateMovedTasks { _ in }
            #expect(!FileManager.default.fileExists(atPath: file.path))
            try scheduler.updateMovedTasks { movedTasks in
                movedTasks.ids = ["moved"]
                movedTasks.owner = "Patient/x"
            }
            #expect(MovedTasks(in: directory) == scheduler.movedTasks)
            #expect(try makeScheduler(.onDisk(directory: directory)).movedTasks == scheduler.movedTasks)

            try Data("{".utf8).write(to: file)
            #expect(MovedTasks(in: directory) == MovedTasks())
        }
    }

    @Test
    func nothingMovesIfItCannotBeStored() throws {
        try withDirectory { directory in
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
}
