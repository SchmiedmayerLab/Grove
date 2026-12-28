//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import GroveFHIRScheduler


/// A backend whose server can't be reached. The test decides what it reports.
@available(iOS 18, macOS 15, watchOS 11, *)
struct UnreachableBackend: SchedulerBackend {
    struct Unreachable: Error {}

    let subject = "Patient/x"
    let stream: AsyncStream<SchedulerBackendUpdate>

    func updates() -> AsyncStream<SchedulerBackendUpdate> {
        stream
    }

    func save(_ changes: [SchedulerChange]) throws -> SchedulerSnapshot {
        throw Unreachable()
    }

    func catchUp() throws -> SchedulerSnapshot {
        throw Unreachable()
    }
}
