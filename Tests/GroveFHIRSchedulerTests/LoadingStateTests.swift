//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import Observation
import Testing


@Suite(.timeLimit(.minutes(1)))
@MainActor
struct LoadingStateTests {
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
    func signingIn() async throws {
        let (stream, updates) = AsyncStream.makeStream(of: FHIRScheduler.BackendUpdate.self)
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks")
        #expect(scheduler.loadingState == .signedOut)

        // A list that is already visible has to notice every change.
        var isOutdated = false
        withObservationTracking {
            _ = scheduler.loadingState
        } onChange: {
            MainActor.assumeIsolated { isOutdated = true }
        }
        let connecting = Task { try await scheduler.connect(to: Backend(updates: stream)) }
        while scheduler.user == nil {
            await Task.yield()
        }
        #expect(isOutdated)
        #expect(scheduler.loadingState == .loading)

        updates.yield(.disconnected(reason: "Lost"))
        try await connecting.value
        #expect(scheduler.loadingState == .failed)

        updates.yield(.snapshot(FHIRScheduler.Snapshot(generation: 1, isCaughtUp: false)))
        while !scheduler.isConnected {
            await Task.yield()
        }
        #expect(scheduler.loadingState == .notLoaded)

        // The device is online again, but the server doesn't let the user read the data.
        updates.yield(.disconnected(reason: "Not allowed"))
        while scheduler.issues.isEmpty {
            await Task.yield()
        }
        #expect(scheduler.loadingState == .failed)

        updates.yield(.snapshot(FHIRScheduler.Snapshot(generation: 2, isCaughtUp: true)))
        while !scheduler.isCaughtUp {
            await Task.yield()
        }
        #expect(scheduler.loadingState == .loaded)
        scheduler.disconnect()
        #expect(scheduler.loadingState == .signedOut)
    }

    /// Firestore can deliver the completions before the tasks. They don't say what the user has to do.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func completionWithoutItsTask() async throws {
        let stored = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: OnDeviceSchedulerBackend(subject: "Patient/1", persistence: .inMemory))
        try await stored.setTasks([TaskDefinition(id: "a", title: "Title", schedule: .daily())], of: .main, revision: 1)
        let completion = try await stored.complete(#require(stored.occurrences(on: LocalDate(.now)).first))
        let (stream, updates) = AsyncStream.makeStream(of: FHIRScheduler.BackendUpdate.self)
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks")
        updates.yield(.snapshot(FHIRScheduler.Snapshot(generation: 1, tasks: [completion.resource], isCaughtUp: false)))
        try await scheduler.connect(to: Backend(updates: stream))
        #expect(scheduler.occurrences(on: LocalDate(.now)).count == 1)
        #expect(scheduler.loadingState == .notLoaded)
    }

    /// The device has tasks, but doesn't know whether they are up to date.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func storedTasks() async throws {
        let stored = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: OnDeviceSchedulerBackend(subject: "Patient/1", persistence: .inMemory))
        let task = TaskDefinition(id: "a", title: "Title", schedule: .once(on: LocalDate(.now).adding(days: 1)))
        try await stored.setTasks([task], of: .main, revision: 1)
        let version = try #require(stored.occurrences(on: LocalDate(.now).adding(days: 1)).first?.version)
        let (stream, updates) = AsyncStream.makeStream(of: FHIRScheduler.BackendUpdate.self)
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks")
        updates.yield(.snapshot(FHIRScheduler.Snapshot(generation: 1, serviceRequests: [version.serviceRequest], isCaughtUp: false)))
        try await scheduler.connect(to: Backend(updates: stream))
        #expect(scheduler.occurrences(on: LocalDate(.now)).isEmpty)
        #expect(scheduler.loadingState == .notUpdated)
        // The tasks on the device are still there, so this is no reason to say that they couldn't be loaded.
        updates.yield(.disconnected(reason: "Lost"))
        while scheduler.issues.isEmpty {
            await Task.yield()
        }
        #expect(scheduler.loadingState == .notUpdated)
        updates.yield(.snapshot(FHIRScheduler.Snapshot(generation: 2, serviceRequests: [version.serviceRequest], isCaughtUp: true)))
        while !scheduler.isCaughtUp {
            await Task.yield()
        }
        #expect(scheduler.issues.isEmpty)
        #expect(scheduler.loadingState == .loaded)
        // What the user sees is still there, so this is no reason to say that nothing could be loaded.
        updates.yield(.disconnected(reason: "Lost"))
        while scheduler.issues.isEmpty {
            await Task.yield()
        }
        #expect(scheduler.loadingState == .loaded)
    }
}
