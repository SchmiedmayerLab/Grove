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
public actor InMemorySchedulerBackend: SchedulerBackend {
    nonisolated public let subject: String

    private var store = ResourceStore()
    private var number = 0
    private let subscribers = BackendSubscribers()

    /// Creates an empty backend.
    ///
    /// - Parameter subject: The reference to the user.
    public init(subject: String = "Patient/local") {
        self.subject = subject
    }

    nonisolated public func updates() -> AsyncStream<SchedulerBackendUpdate> {
        subscribers.makeStream {
            await self.snapshot()
        }
    }

    public func save(_ changes: [SchedulerChange]) throws -> SchedulerSnapshot {
        do {
            _ = try store.apply(changes)
        } catch let refusal as ResourceStore.Refusal {
            subscribers.send(.problem(.refused(changes, reason: refusal.reason)))
        }
        number += 1
        let snapshot = snapshot()
        subscribers.send(.snapshot(snapshot))
        return snapshot
    }

    public func catchUp() -> SchedulerSnapshot {
        snapshot()
    }

    private func snapshot() -> SchedulerSnapshot {
        store.snapshot(number: number)
    }
}
