//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import Testing


/// Tests what happens if the user signs out, or another one signs in, while something is being stored for a task set (B8).
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct SwitchingUsersTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func task(_ id: String) -> TaskDefinition {
        TaskDefinition(id: id, title: "Title", schedule: .daily(at: "09:00"))
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func makeScheduler(_ backend: ControllableBackend) throws -> FHIRScheduler {
        let now = try Date("2027-01-05T08:00:00Z", strategy: .iso8601)
        let environment = FHIRScheduler.Environment(now: { now }, timeZone: { .gmt })
        return FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: backend, environment: environment)
    }

    /// Runs a call for the first user, and signs them out while the backend is storing something for it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func interrupt(
        _ scheduler: FHIRScheduler,
        of first: ControllableBackend,
        next second: ControllableBackend?,
        during call: @escaping @MainActor () async throws -> FHIRScheduler.TaskSetStatus
    ) async throws -> FHIRScheduler.TaskSetStatus {
        await first.hold(onlySaves: true)
        let call = Task { try await call() }
        while await first.numberOfHeldCalls == 0 {
            try await Task.sleep(for: .milliseconds(2))
        }
        scheduler.disconnect()
        if let second {
            try await scheduler.connect(to: second)
        }
        await first.release()
        return try await call.value
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func registrationStops(isNextUserSignedIn: Bool) async throws {
        let (first, second) = (ControllableBackend("Patient/1"), ControllableBackend("Patient/2"))
        let scheduler = try Self.makeScheduler(first)
        let status = try await Self.interrupt(scheduler, of: first, next: isNextUserSignedIn ? second : nil) {
            try await scheduler.register([Self.task("a"), Self.task("b")], as: .main, revision: 1)
        }
        #expect(status == .cancelled)
        // The first task was being stored already, but the second one wasn't.
        #expect(await first.saved.count == 1)
        #expect(await second.saved.isEmpty)
        #expect(scheduler.occurrences(on: "2027-01-05").isEmpty)
        #expect(scheduler.issues.isEmpty)
    }

    /// If the other scheduler heard that the import has finished, it would delete completions that aren't stored anywhere else.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func importStops(isNextUserSignedIn: Bool) async throws {
        let (first, second) = (ControllableBackend("Patient/1"), ControllableBackend("Patient/2"))
        let scheduler = try Self.makeScheduler(first)
        try await scheduler.register([Self.task("bp")], as: .main, revision: 1)
        let firstDate: LocalDate = "2026-01-01"
        let other = EarlierSchedulerTests.OtherScheduler((0..<150).map { firstDate.adding(days: $0) })
        let status = try await Self.interrupt(scheduler, of: first, next: isNextUserSignedIn ? second : nil) {
            try await scheduler.importCompletions(from: other, for: .main)
        }
        #expect(status == .cancelled)
        // One call stores up to 100 completions, and the second one never comes.
        #expect(await first.saved.map(\.count) == [1, 100])
        #expect(await second.saved.isEmpty)
        #expect(other.users == ["Patient/1"])
        #expect(other.imports.isEmpty)
    }
}
