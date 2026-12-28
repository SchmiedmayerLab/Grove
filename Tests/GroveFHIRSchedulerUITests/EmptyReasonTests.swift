//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
@testable import GroveFHIRSchedulerUI
import Observation
import Testing


@Suite(.timeLimit(.minutes(1)))
@MainActor
struct EmptyReasonTests {
    /// A backend that only says what the test wants.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private struct Backend: FHIRScheduler.Backend {
        struct Unreachable: Error {}

        let subject = "Patient/1"
        let updates: AsyncStream<FHIRScheduler.BackendUpdate>

        func save(_ changes: [FHIRScheduler.Change]) throws -> FHIRScheduler.Snapshot {
            throw Unreachable()
        }

        func catchUp() throws -> FHIRScheduler.Snapshot {
            throw Unreachable()
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func reasonsWhileSigningIn() async throws {
        let (stream, updates) = AsyncStream.makeStream(of: FHIRScheduler.BackendUpdate.self)
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks")
        #expect(EmptyReason(of: scheduler) == .signedOut)

        // A list that is already visible has to notice every change.
        var isOutdated = false
        withObservationTracking {
            _ = EmptyReason(of: scheduler)
        } onChange: {
            MainActor.assumeIsolated { isOutdated = true }
        }
        let connecting = Task { try await scheduler.connect(to: Backend(updates: stream)) }
        while scheduler.user == nil {
            await Task.yield()
        }
        #expect(isOutdated)
        #expect(EmptyReason(of: scheduler) == .loading)

        updates.yield(.disconnected(reason: "Lost"))
        try await connecting.value
        #expect(EmptyReason(of: scheduler) == .unreadable)

        updates.yield(.snapshot(FHIRScheduler.Snapshot(generation: 1, isCaughtUp: false)))
        while !scheduler.isConnected {
            await Task.yield()
        }
        #expect(EmptyReason(of: scheduler) == .notLoaded)

        updates.yield(.snapshot(FHIRScheduler.Snapshot(generation: 2, isCaughtUp: true)))
        while !scheduler.isCaughtUp {
            await Task.yield()
        }
        #expect(EmptyReason(of: scheduler) == .nothingToDo)
        scheduler.disconnect()
        #expect(EmptyReason(of: scheduler) == .signedOut)
    }

    /// If the device has tasks, but none on this day, it doesn't matter whether it is online.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func storedTasksAreEnough() async throws {
        let stored = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: OnDeviceSchedulerBackend(subject: "Patient/1", persistence: .inMemory))
        let task = TaskDefinition(id: "a", title: "Title", schedule: .once(on: LocalDate(.now).adding(days: 1)))
        try await stored.register([task], as: "https://example.org/set", revision: 1)
        let version = try #require(stored.occurrences(on: LocalDate(.now).adding(days: 1)).first?.version)
        let (stream, updates) = AsyncStream.makeStream(of: FHIRScheduler.BackendUpdate.self)
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks")
        updates.yield(.snapshot(FHIRScheduler.Snapshot(generation: 1, serviceRequests: [version.serviceRequest], isCaughtUp: false)))
        try await scheduler.connect(to: Backend(updates: stream))
        #expect(scheduler.occurrences(on: LocalDate(.now)).isEmpty)
        #expect(EmptyReason(of: scheduler) == .nothingToDo)
    }
}
