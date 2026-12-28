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
struct UnreachableBackend: FHIRScheduler.Backend {
    struct Unreachable: Error {}

    let subject = "Patient/x"
    let stream: AsyncStream<FHIRScheduler.BackendUpdate>

    func updates() -> AsyncStream<FHIRScheduler.BackendUpdate> {
        stream
    }

    func save(_ changes: [FHIRScheduler.Change]) throws -> FHIRScheduler.Snapshot {
        throw Unreachable()
    }

    func catchUp() throws -> FHIRScheduler.Snapshot {
        throw Unreachable()
    }
}
