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


/// Keeps everything in memory, but can't store completions while it is broken.
@available(iOS 18, macOS 15, watchOS 11, *)
private actor BreakableBackend: FHIRScheduler.Backend {
    struct Failure: Error {}

    private let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
    private var isBroken = false
    private(set) var numberOfFailures = 0

    nonisolated var subject: String {
        backend.subject
    }

    nonisolated var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
        backend.updates
    }

    func setBroken(_ isBroken: Bool) {
        self.isBroken = isBroken
    }

    func save(_ changes: [FHIRScheduler.Change]) async throws -> FHIRScheduler.Snapshot {
        guard !isBroken || changes.allSatisfy({ $0.reference.hasPrefix("ServiceRequest/") }) else {
            numberOfFailures += 1
            throw Failure()
        }
        return try await backend.save(changes)
    }

    func catchUp() async throws -> FHIRScheduler.Snapshot {
        try await backend.catchUp()
    }
}


/// What is left in the old scheduler when the app is started again. It always uses the current time, so all dates are relative to today.
@Suite(.timeLimit(.minutes(5)))
@MainActor
struct OldDataAtTheNextStartTests {
    /// A directory for the old scheduler's data. The scheduler can still use it after the test, so it isn't deleted.
    private let directory = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)

    /// A walk, and an ECG that comes 5 days after the walk or the last ECG.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func tasks(on today: LocalDate) -> [TaskDefinition] {
        [
            TaskDefinition("bp", .daily(at: "09:00")),
            TaskDefinition("walk", .once(on: today.adding(days: -4), at: "12:00")),
            TaskDefinition("ecg", .once(at: "12:00", starting: .after([.init(task: "walk", days: 5), .init(task: "ecg", days: 5)])))
        ]
    }

    /// Creates the ECG that is due 5 days later in the old scheduler, as `StudyManager` does when the user has done a walk or an ECG.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func createNextECG(after day: Int, at date: Date, on device: Device) throws {
        try device.old.createOrUpdateTask(
            id: "ecg",
            title: "Title",
            instructions: "Instructions",
            schedule: .once(at: Device.date(day + 5, hour: 12)),
            effectiveFrom: date,
            shadowedOutcomesHandling: .delete
        )
    }

    /// A device on which someone has done the walk 4 days ago, which has led to an ECG tomorrow.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func makeDevice(_ backend: any FHIRScheduler.Backend) throws -> Device {
        let device = Device(backend, persistence: .onDisk(directory: directory))
        try device.createOldTask("bp", since: -1, .daily(hour: 9, minute: 0, startingAt: Device.date(-1)))
        try device.createOldTask("walk", since: -4, .once(at: Device.date(-4, hour: 12)))
        try device.completeOldEvents("walk", on: -4)
        let doneAt = Device.date(-4, hour: 13)
        try #require(try device.old.queryAllOutcomes().first).setValue(forKey: \.completionDate, to: doneAt)
        try createNextECG(after: -4, at: doneAt, on: device)
        try device.old.context.save()
        return device
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func occurrences(on device: Device) -> [String] {
        device.new.occurrences(in: device.today.adding(days: -9)...device.today.adding(days: 9)).compactMap { occurrence in
            let day = occurrence.date.dayNumber - device.today.dayNumber
            return occurrence.id.task.value == "bp" && day > 0 ? nil : "\(occurrence.id.task.value) \(day) \(occurrence.state)"
        }
    }

    /// The user does something on a screen that was still open when the tasks moved, but the new scheduler can't store it at that moment.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionsThatCannotBeStoredRightAway() async throws {
        let backend = BreakableBackend()
        do {
            let device = try makeDevice(backend)
            let events = try device.old.queryEvents(for: Device.date(0)..<Device.date(2)).filter { event in
                event.task.id == "ecg" || event.occurrence.start < Device.date(1)
            }
            #expect(events.map(\.task.id) == ["bp", "ecg"])
            #expect(try await device.migration.register(tasks(on: device.today), as: .main, revision: 1) == .done)
            await backend.setBroken(true)
            for event in events {
                try event.complete(ignoreCompletionPolicy: true)
            }
            // This deletes the outcome of the ECG, because the user did it before its time.
            try createNextECG(after: 0, at: .now, on: device)
            try device.old.context.save()
            #expect(try device.old.queryAllOutcomes().map(\.task.id).sorted() == ["bp", "walk"])
            for _ in 0..<1000 where await backend.numberOfFailures == 0 {
                try await Swift::Task.sleep(for: .milliseconds(5))
            }
            #expect(await backend.numberOfFailures > 0)
            #expect(occurrences(on: device) == ["walk -4 done", "bp -1 open", "bp 0 open", "ecg 1 open"])
            device.new.disconnect()
        }
        await backend.setBroken(false)
        for start in 1...2 {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            #expect(try await device.migration.register(tasks(on: device.today), as: .main, revision: 1) == .done)
            #expect(occurrences(on: device) == ["walk -4 done", "bp -1 open", "bp 0 done", "ecg 1 done", "ecg 5 open"])
            #expect(try device.old.queryAllTasks().isEmpty, "start \(start)")
        }
    }

    /// The device can't write down that the user has done something on such a screen, for example because its storage is full. It is imported anyway.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionThatCannotBeRecorded() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let record = directory.appending(component: "moved-tasks.json")
        let expected = ["walk -4 done", "bp -1 open", "bp 0 open", "ecg 1 done", "ecg 5 open"]
        do {
            let device = try makeDevice(backend)
            let event = try #require(try device.old.queryEvents(for: Device.date(1)..<Device.date(2)).first { $0.task.id == "ecg" })
            #expect(try await device.migration.register(tasks(on: device.today), as: .main, revision: 1) == .done)
            // Nothing can replace a directory that isn't empty.
            let content = try Data(contentsOf: record)
            try FileManager.default.removeItem(at: record)
            try FileManager.default.createDirectory(at: record.appending(component: "a"), withIntermediateDirectories: true)
            #expect(throws: (any Error).self) {
                try device.old.updateMovedTasks { $0.remove("bp") }
            }
            try event.complete(ignoreCompletionPolicy: true)
            for _ in 0..<1000 where occurrences(on: device) != expected {
                try await Swift::Task.sleep(for: .milliseconds(5))
            }
            #expect(occurrences(on: device) == expected)
            #expect(device.old.movedTasks.moves["ecg"]?.restoredEvents.isEmpty == true)
            try FileManager.default.removeItem(at: record)
            try content.write(to: record)
            try device.old.context.save()
        }
        let device = Device(backend, persistence: .onDisk(directory: directory))
        #expect(try await device.migration.register(tasks(on: device.today), as: .main, revision: 1) == .done)
        #expect(occurrences(on: device) == expected)
        #expect(try device.old.queryAllTasks().isEmpty)
    }

    /// The study removes the ECG right after it has moved, but it is still on a screen. What the user does there is imported, and the old data stays.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func taskThatIsRemovedRightAfterItHasMoved() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        let expected = ["walk -4 done", "bp -1 open", "bp 0 open", "ecg 1 done"]
        for start in 0..<3 {
            let device = try start == 0 ? makeDevice(backend) : Device(backend, persistence: .onDisk(directory: directory))
            let tasks = tasks(on: device.today)
            if start == 0 {
                let event = try #require(try device.old.queryEvents(for: Device.date(1)..<Device.date(2)).first { $0.task.id == "ecg" })
                #expect(try await device.migration.register(tasks, as: .main, revision: 1) == .done)
                #expect(try await device.migration.register(tasks.filter { $0.id != "ecg" }, as: .main, revision: 2) == .done)
                try event.complete(ignoreCompletionPolicy: true)
                try device.old.context.save()
                device.new.disconnect()
                continue
            }
            #expect(try await device.migration.register(tasks.filter { $0.id != "ecg" }, as: .main, revision: 2) == .done)
            #expect(occurrences(on: device) == expected)
            #expect(try device.old.queryAllTasks().map(\.id) == ["ecg"])
            #expect(try device.oldEvents.isEmpty)
            #expect(try device.migration.unimportedOutcomes().isEmpty)
        }
    }

    /// Without the old data, the tasks would have no past, and that could never be corrected. So nothing is registered until it can be read.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func oldDataThatCannotBeRead() async throws {
        let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
        _ = try makeDevice(backend)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.path.contains(".sqlite") }
        #expect(!files.isEmpty)
        for file in files {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        }
        do {
            let device = Device(backend, persistence: .onDisk(directory: directory))
            await #expect(throws: (any Error).self) {
                try await device.migration.register(tasks(on: device.today), as: .main, revision: 1)
            }
            #expect(occurrences(on: device).isEmpty)
            device.new.disconnect()
        }
        for file in files {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
        let device = Device(backend, persistence: .onDisk(directory: directory))
        #expect(try await device.migration.register(tasks(on: device.today), as: .main, revision: 1) == .done)
        #expect(occurrences(on: device) == ["walk -4 done", "bp -1 open", "bp 0 open", "ecg 1 open"])
    }

    /// An app that lets different people sign in deletes the old data when someone signs out. Nothing of it may come back when the app is started again.
    ///
    /// - Parameter isStartedAgain: Whether the old scheduler has already deleted the tasks that have moved. Then, it only knows when they were done.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func nextUserGetsNothing(isStartedAgain: Bool) async throws {
        do {
            let backend = OnDeviceSchedulerBackend(subject: "Patient/a", persistence: .inMemory)
            var device = try makeDevice(backend)
            // The user has done this one before its time, so the old scheduler has deleted its outcome, and the import restores it.
            try createNextECG(after: 0, at: Device.date(0), on: device)
            try device.old.context.save()
            #expect(try await device.migration.register(tasks(on: device.today), as: .main, revision: 1) == .done)
            if isStartedAgain {
                device = Device(backend, persistence: .onDisk(directory: directory))
                #expect(try await device.migration.register(tasks(on: device.today), as: .main, revision: 1) == .done)
                #expect(try device.old.queryAllTasks().isEmpty)
            }
            #expect(occurrences(on: device) == ["walk -4 done", "bp -1 open", "bp 0 open", "ecg 1 done", "ecg 5 open"])
            device.new.disconnect()
            try device.migration.deleteEarlierData()
        }
        let device = Device(OnDeviceSchedulerBackend(subject: "Patient/b", persistence: .inMemory), persistence: .onDisk(directory: directory))
        #expect(try device.old.queryAllTasks().isEmpty)
        #expect(try device.old.queryAllOutcomes().isEmpty)
        #expect(device.old.movedTasks.ids == ["bp", "walk", "ecg"])
        #expect(device.old.movedTasks.lastDeletedOutcomes.isEmpty)
        #expect(device.old.movedTasks.moves.values.allSatisfy { $0.restoredEvents.isEmpty })
        // An old part of the app still registers its tasks there, but the user doesn't see them twice.
        try device.createOldTask("bp", since: 0, .daily(hour: 9, minute: 0, startingAt: Device.date(0)))
        #expect(try device.oldEvents.isEmpty)
        #expect(try await device.migration.register(tasks(on: device.today), as: .main, revision: 1) == .done)
        #expect(occurrences(on: device) == ["bp 0 open"])
    }

    /// Each of the user's devices has old data of its own. A device that never had any can also be the first one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func severalDevices(isDeviceWithoutOldDataFirst: Bool) async throws {
        let server = TestServer()
        func makeDevice(doneOn days: [Int]) async throws -> (device: Device, backend: ManualServerBackend) {
            let backend = await ManualServerBackend(server: server)
            let device = Device(backend)
            if !days.isEmpty {
                try device.createOldTask(since: -3, .daily(hour: 9, minute: 0, startingAt: Device.date(-3)))
                for day in days {
                    try device.completeOldEvents(on: day)
                }
            }
            return (device, backend)
        }
        var devices = [try await makeDevice(doneOn: [-3, -2]), try await makeDevice(doneOn: [-2, -1])]
        devices.insert(try await makeDevice(doneOn: []), at: isDeviceWithoutOldDataFirst ? 0 : 2)
        for (device, backend) in devices {
            #expect(try await device.migrate(TaskDefinition("bp", .daily(at: "09:00"))) == .done)
            await backend.send()
        }
        // On this day, the user has done it on both devices.
        for (device, _) in devices {
            #expect(await device.new.refresh())
            #expect(device.newOccurrences == ["bp -3 09:00 done", "bp -2 09:00 done", "bp -1 09:00 done", "bp 0 09:00"])
            #expect(device.new.occurrences(on: device.today.adding(days: -2)).map(\.completions.count) == [2])
            #expect(device.new.pendingChanges.isEmpty)
            #expect(try device.oldEvents.isEmpty)
        }
    }
}
