//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// Keeps the scheduler's data in memory, for tests, previews and simulators.
@available(iOS 18, macOS 15, watchOS 11, *)
public actor InMemorySchedulerBackend: FHIRScheduler.Backend {
    nonisolated public let subject: String

    private var store = ResourceStore()
    private var generation = 0
    private let subscribers = BackendSubscribers()

    /// Creates an empty backend.
    ///
    /// - Parameter subject: The reference to the user.
    public init(subject: String = "Patient/local") {
        self.subject = subject
    }

    nonisolated public func updates() -> AsyncStream<FHIRScheduler.BackendUpdate> {
        subscribers.makeStream {
            await self.snapshot()
        }
    }

    public func save(_ changes: [FHIRScheduler.Change]) throws -> FHIRScheduler.Snapshot {
        do {
            _ = try store.apply(changes)
        } catch let refusal as ResourceStore.Refusal {
            subscribers.send(.refused(changes, reason: refusal.reason))
        }
        generation += 1
        let snapshot = snapshot()
        subscribers.send(.snapshot(snapshot))
        return snapshot
    }

    public func catchUp() -> FHIRScheduler.Snapshot {
        snapshot()
    }

    private func snapshot() -> FHIRScheduler.Snapshot {
        store.snapshot(generation: generation)
    }
}
