//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import GroveFHIRScheduler


/// Keeps everything in memory, but can't store completions while it is broken.
@available(iOS 18, macOS 15, watchOS 11, *)
package actor BreakableBackend: FHIRScheduler.Backend {
    package struct Failure: Error {}

    private let backend = OnDeviceSchedulerBackend(persistence: .inMemory)
    private var isBroken: Bool
    package private(set) var numberOfFailures = 0

    nonisolated package var subject: String {
        backend.subject
    }

    nonisolated package var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
        backend.updates
    }

    package init(isBroken: Bool) {
        self.isBroken = isBroken
    }

    package func setBroken(_ isBroken: Bool) {
        self.isBroken = isBroken
    }

    package func save(_ changes: [FHIRScheduler.Change]) async throws -> FHIRScheduler.Snapshot {
        guard !isBroken || changes.allSatisfy({ $0.reference.hasPrefix("ServiceRequest/") }) else {
            numberOfFailures += 1
            throw Failure()
        }
        return try await backend.save(changes)
    }

    package func catchUp() async throws -> FHIRScheduler.Snapshot {
        try await backend.catchUp()
    }
}
