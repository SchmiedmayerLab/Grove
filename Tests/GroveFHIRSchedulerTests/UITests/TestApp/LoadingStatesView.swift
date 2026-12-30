//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import GroveFHIRScheduler
import GroveFHIRSchedulerUI
import SwiftUI


/// Shows an empty list. The button does what a server would do while the data of the user is loaded.
struct LoadingStatesView: View {
    private struct Backend: FHIRScheduler.Backend {
        struct Unreachable: Error {}

        let subject = "Patient/local"
        let updates: AsyncStream<FHIRScheduler.BackendUpdate>
        let continuation: AsyncStream<FHIRScheduler.BackendUpdate>.Continuation

        init() {
            (updates, continuation) = AsyncStream.makeStream()
        }

        func save(_ changes: [FHIRScheduler.Change]) throws -> FHIRScheduler.Snapshot {
            throw Unreachable()
        }

        func catchUp() throws -> FHIRScheduler.Snapshot {
            throw Unreachable()
        }
    }

    private enum Step: String, CaseIterable {
        case connect = "Connect"
        case refuse = "Refuse"
        case goOffline = "Go Offline"
        case loadStoredTasks = "Load Stored Tasks"
    }

    @State private var scheduler = FHIRScheduler(identifierSystem: "https://example.org/test-app/examples")
    @State private var backend = Backend()
    @State private var nextSteps = Step.allCases[...]

    var body: some View {
        TaskList()
            .environment(scheduler)
            .toolbar {
                if let step = nextSteps.first {
                    Button(step.rawValue) {
                        nextSteps = nextSteps.dropFirst()
                        Task {
                            try await perform(step)
                        }
                    }
                }
            }
    }

    private func perform(_ step: Step) async throws {
        switch step {
        case .connect:
            try await scheduler.connect(to: backend)
        case .refuse:
            backend.continuation.yield(.disconnected(reason: "The user may not read this."))
        case .goOffline:
            backend.continuation.yield(.snapshot(FHIRScheduler.Snapshot(generation: 1, isCaughtUp: false)))
        case .loadStoredTasks:
            try await loadStoredTasks()
        }
    }

    /// The device already has a task, but none for today.
    private func loadStoredTasks() async throws {
        let stored = OnDeviceSchedulerBackend(subject: backend.subject, persistence: .inMemory)
        let task = TaskDefinition(id: "walk", title: "Walk", schedule: .once(on: LocalDate(.now).adding(days: 7)))
        try await FHIRScheduler(identifierSystem: scheduler.identifierSystem, backend: stored)
            .setTasks([task], of: .main, revision: 1)
        let snapshot = try await stored.catchUp()
        backend.continuation.yield(.snapshot(FHIRScheduler.Snapshot(generation: 2, serviceRequests: snapshot.serviceRequests, isCaughtUp: false)))
    }
}
