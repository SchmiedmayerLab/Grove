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
import Testing


/// Tests how the scheduler takes over the tasks of another one, with a stand-in for the other one.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct EarlierSchedulerTests {
    /// The other scheduler, with completions of the task "bp" at 9:00.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    final class OtherScheduler: EarlierScheduler {
        struct Failure: Error {}

        var dates: [LocalDate]
        /// Dates that the user completes while the import is running, one for each time that the completions are read.
        var laterDates: [LocalDate] = []
        var fails = false
        /// How often it was asked about a task.
        private(set) var numberOfAdaptations = 0
        /// The users for whom the completions were read.
        private(set) var users: [String] = []
        private(set) var imports: [Set<String>] = []
        /// How many completions were stored after each import, and whether the server had confirmed them.
        private(set) var results: [String] = []

        init(_ dates: [LocalDate]) {
            self.dates = dates
        }

        func adapt(_ definition: TaskDefinition, today: LocalDate) throws -> TaskDefinition {
            numberOfAdaptations += 1
            guard !fails else {
                throw Failure()
            }
            var definition = definition
            definition.firstDay = today.adding(days: -3)
            return definition
        }

        func completions(for user: String) throws -> [EarlierCompletion] {
            guard !fails else {
                throw Failure()
            }
            users.append(user)
            defer {
                dates += laterDates.prefix(1)
                laterDates = Array(laterDates.dropFirst())
            }
            return dates.map { date in
                let start = TimeZone.gmt.date(of: date, at: "09:00")
                return EarlierCompletion(
                    id: "completion-\(date)",
                    task: "bp",
                    date: date,
                    time: "09:00",
                    completedAt: start,
                    timeZone: .gmt,
                    origin: EarlierCompletion.Origin(task: "bp", effectiveFrom: start, start: start)
                )
            }
        }

        func didImport(_ completions: Set<String>, of tasks: Set<String>, isConfirmed: Bool) throws {
            imports.append(tasks)
            results.append("\(completions.count) \(isConfirmed ? "confirmed" : "waiting")")
        }
    }

    /// A backend whose server gets a completion from another device right before the first ones of this device, and answers while more are stored.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private actor OvertakenBackend: FHIRScheduler.Backend {
        nonisolated let subject: String
        private let server: SimulatedServer
        private let backend: SimulatedServerBackend
        private var numberOfImports = 0

        nonisolated var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
            backend.updates
        }

        init(_ backend: SimulatedServerBackend, server: SimulatedServer) {
            self.subject = backend.subject
            self.backend = backend
            self.server = server
        }

        func save(_ changes: [FHIRScheduler.Change]) async throws -> FHIRScheduler.Snapshot {
            if case .complete = changes.first {
                numberOfImports += 1
                if numberOfImports == 1 {
                    _ = await server.receive(Array(changes.prefix(1)))
                } else if numberOfImports == 2 {
                    await backend.send()
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            return await backend.save(changes)
        }

        func catchUp() async throws -> FHIRScheduler.Snapshot {
            try await backend.catchUp()
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let set = "https://example.org/my-app/task-sets/main"
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let tasks = [TaskDefinition(id: "bp", title: "Title", schedule: .daily(at: "09:00"))]

    /// It is 5 January 2027.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func makeScheduler(_ backend: (any FHIRScheduler.Backend)?) throws -> FHIRScheduler {
        let now = try Date("2027-01-05T08:00:00Z", strategy: .iso8601)
        let environment = FHIRScheduler.Environment(
            now: { now },
            timeZone: { .gmt },
            retryDelay: { _ in .milliseconds(5) },
            connectionTimeout: .milliseconds(50)
        )
        return FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks", backend: backend, environment: environment)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func states(_ scheduler: FHIRScheduler) -> [TaskOccurrence.State] {
        scheduler.occurrences(in: "2027-01-01"..."2027-01-05").map(\.state)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool) async {
        let end = ContinuousClock.now + .seconds(20)
        while await !condition() {
            guard ContinuousClock.now < end else {
                Issue.record("The condition never became true.", sourceLocation: sourceLocation)
                return
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func tasksMoveWithTheirCompletions() async throws {
        let scheduler = try Self.makeScheduler(OnDeviceSchedulerBackend(persistence: .inMemory))
        let other = OtherScheduler(["2027-01-01", "2027-01-03"])
        #expect(try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other) == .done)
        // The task applies from 2 January on, but a completion from before is shown too.
        #expect(Self.states(scheduler) == [.done, .open, .done, .open, .open])
        #expect(other.imports == [["bp"]])
        #expect(try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other) == .done)
        #expect(Self.states(scheduler) == [.done, .open, .done, .open, .open])
        #expect(other.imports == [["bp"], ["bp"]])
        // The other scheduler is only asked about tasks that aren't stored.
        #expect(other.numberOfAdaptations == 1)
        #expect(other.results == ["2 confirmed", "2 confirmed"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func waitsForTheServer() async throws {
        let backend = ControllableBackend()
        await backend.setOnline(false)
        let scheduler = try Self.makeScheduler(backend)
        let other = OtherScheduler(["2027-01-03"])
        #expect(try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other) == .waiting)
        #expect(other.numberOfAdaptations == 0)
        #expect(other.imports.isEmpty)
        await backend.setOnline(true)
        await eventually { !other.imports.isEmpty }
        #expect(Self.states(scheduler) == [.open, .done, .open, .open])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func importedForTheUserWhoIsSignedInThen() async throws {
        let first = ControllableBackend("Patient/a")
        await first.setOnline(false)
        let scheduler = try Self.makeScheduler(nil)
        scheduler.startConnecting(to: first)
        let other = OtherScheduler(["2027-01-03"])
        #expect(try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other) == .waiting)
        scheduler.disconnect()
        try await scheduler.connect(to: ControllableBackend("Patient/b"))
        try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        #expect(Set(other.users) == ["Patient/b"])
        #expect(await first.saved.isEmpty)
    }

    /// A task that is shown without its completions would look as if the user hadn't done it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func doesNotWaitUntilTheServerHasConfirmedTheTasks() async throws {
        let server = SimulatedServer()
        let backend = await SimulatedServerBackend(server: server, isOnline: true)
        let scheduler = try Self.makeScheduler(backend)
        let other = OtherScheduler(["2027-01-03"])
        #expect(try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other) == .done)
        #expect(scheduler.pendingChanges.count == 2)
        #expect(Self.states(scheduler) == [.open, .done, .open, .open])
        #expect(other.imports == [["bp"]])
        // The other scheduler must not delete anything before the server has it.
        #expect(other.results == ["1 waiting"])
        await backend.send()
        try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        #expect(other.results == ["1 waiting", "1 confirmed"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func importsWhatTheUserCompletesInTheMeantime() async throws {
        let scheduler = try Self.makeScheduler(OnDeviceSchedulerBackend(persistence: .inMemory))
        let other = OtherScheduler(["2027-01-02"])
        other.laterDates = ["2027-01-03", "2027-01-04"]
        try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        #expect(Self.states(scheduler) == [.done, .done, .done, .open])
        #expect(other.imports.count == 1)

        other.dates.append("2027-01-05")
        #expect(try await scheduler.importCompletions(from: other, for: Self.set) == .done)
        #expect(Self.states(scheduler) == [.done, .done, .done, .done])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nothingIsStoredIfTheOtherSchedulerCannotBeRead() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        let other = OtherScheduler(["2027-01-03"])
        other.fails = true
        await #expect(throws: OtherScheduler.Failure.self) {
            try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        }
        #expect(await backend.saved.isEmpty)
        other.fails = false
        await eventually { !other.imports.isEmpty }
        #expect(Self.states(scheduler) == [.open, .done, .open, .open])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func triesAgainIfCompletionsCannotBeStored() async throws {
        let backend = ControllableBackend()
        await backend.setFailsToSave { $0.contains { if case .complete = $0 { true } else { false } } }
        let scheduler = try Self.makeScheduler(backend)
        let other = OtherScheduler(["2027-01-03"])
        await #expect(throws: ControllableBackend.Failure.self) {
            try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        }
        #expect(other.imports.isEmpty)
        await backend.setFailsToSave { _ in false }
        await eventually { !other.imports.isEmpty }
        #expect(Self.states(scheduler) == [.open, .done, .open, .open])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedCompletionsDoNotKeepTheImportFromEnding() async throws {
        let backend = ControllableBackend()
        await backend.setRefuses { $0.contains { if case .complete = $0 { true } else { false } } }
        let scheduler = try Self.makeScheduler(backend)
        let other = OtherScheduler(["2027-01-03"])
        #expect(try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other) == .done)
        #expect(other.imports == [["bp"]])
        await eventually { !scheduler.issues.isEmpty }
        // The other scheduler has to keep what isn't stored, although nothing is waiting for the server any more.
        await scheduler.refresh()
        #expect(scheduler.pendingChanges.isEmpty)
        #expect(Set(other.results) == ["0 waiting"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func manyCompletionsAreStoredInParts() async throws {
        let backend = ControllableBackend()
        let scheduler = try Self.makeScheduler(backend)
        let first: LocalDate = "2026-01-01"
        let other = OtherScheduler((0..<250).map { first.adding(days: $0) })
        try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        #expect(await backend.saved.map(\.count) == [1, 100, 100, 50])
        #expect(scheduler.occurrences(in: "2026-01-01"..."2026-12-31").count { $0.state == .done } == 250)
    }

    /// An app can give up on the other scheduler, for example if its database is damaged.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func failedImportDoesNotKeepTheAppFromUsingTheTaskSet() async throws {
        let scheduler = try Self.makeScheduler(ControllableBackend())
        let other = OtherScheduler(["2027-01-03"])
        other.fails = true
        await #expect(throws: OtherScheduler.Failure.self) {
            try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        }
        #expect(try await scheduler.register(Self.tasks, as: Self.set, revision: 1) == .done)
        #expect(Self.states(scheduler) == [.open])

        await #expect(throws: OtherScheduler.Failure.self) {
            try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        }
        #expect(try await scheduler.end(Self.set, run: 1, on: "2027-01-05") == .done)
        #expect(Self.states(scheduler).isEmpty)
    }

    /// Two devices have the same data in the other scheduler, for example because one was set up from a backup of the other one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionsThatAreStoredAlreadyDoNotKeepOthersFromBeingStored() async throws {
        let server = SimulatedServer()
        var devices: [(backend: SimulatedServerBackend, scheduler: FHIRScheduler)] = []
        for _ in 0..<2 {
            let backend = await SimulatedServerBackend(server: server, isOnline: true)
            devices.append((backend, try Self.makeScheduler(backend)))
        }
        try await devices[0].scheduler.register(Self.tasks, as: Self.set, revision: 1)
        await devices[0].backend.send()
        let first = OtherScheduler(["2027-01-02", "2027-01-03"])
        let second = OtherScheduler(["2027-01-02", "2027-01-03", "2027-01-04"])
        try await devices[1].scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: second)
        try await devices[0].scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: first)
        await devices[0].backend.send()
        // The server refuses the call of the second device, because it contains completions that are there already.
        await devices[1].backend.send()
        await eventually {
            await devices[1].backend.send()
            return devices[1].scheduler.pendingChanges.isEmpty && Self.states(devices[1].scheduler) == [.done, .done, .done, .open]
        }
        #expect(devices[1].scheduler.issues.isEmpty)
        await devices[0].scheduler.refresh()
        #expect(Self.states(devices[0].scheduler) == [.done, .done, .done, .open])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func partOfAnImportIsRefusedWhileItIsRunning() async throws {
        let server = SimulatedServer()
        let backend = await SimulatedServerBackend(server: server, isOnline: true)
        let scheduler = try Self.makeScheduler(OvertakenBackend(backend, server: server))
        let first: LocalDate = "2026-06-01"
        let other = OtherScheduler((0..<150).map { first.adding(days: $0) })
        try await scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        await eventually {
            await backend.send()
            return scheduler.pendingChanges.isEmpty && scheduler.recordIDs.count == 150
        }
        #expect(scheduler.issues.isEmpty)
    }

    /// A newer registration has its own import, with other tasks.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func importThatWaitsIsNotReplaced() async throws {
        let backend = ControllableBackend()
        await backend.hold()
        let scheduler = try Self.makeScheduler(backend)
        let other = OtherScheduler(["2027-01-03"])
        async let status = scheduler.register(Self.tasks, as: Self.set, revision: 1, run: 1, from: other)
        await eventually { await backend.numberOfHeldCalls == 1 }
        let outdated = OtherScheduler([])
        #expect(try await scheduler.importCompletions(from: outdated, for: Self.set) == .waiting)
        await backend.release()
        #expect(try await status == .done)
        #expect(other.imports == [["bp"]])
        #expect(outdated.imports.isEmpty)
    }
}
