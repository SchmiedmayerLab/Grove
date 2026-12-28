//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
package import GroveFHIRScheduler
package import ModelsR4
import Testing


/// What all backends have in common, whatever they store the resources in.
///
/// The names in parentheses are the guarantees in `docs/fhir-scheduler/backends.md`.
@available(iOS 18, macOS 15, watchOS 11, *)
package enum BackendContract: CaseIterable, Sendable {
    /// Own changes are visible at once (B2), and every kind of change has its effect.
    case changesAreVisibleAtOnce
    /// Changes have no effect if the resource exists (B4) or its status has already changed (B5), and then the whole call has none (B9).
    case refusedChangesHaveNoEffect
    /// Every subscriber gets a snapshot at first and after every change.
    case everySubscriberGetsSnapshots
    /// Nothing is lost on the device (B1), and the resources stay as they are (B6).
    case dataSurvivesARestart
    /// A backend only contains the resources of its user (B8).
    case usersAreSeparated
    /// Calls at the same time don't disturb each other, and each one sees its own change (B2).
    case simultaneousCalls
    /// The scheduler can register, change, complete, undo and end tasks.
    case schedulerWorks

    /// Checks the backend.
    ///
    /// - Parameter makeBackend: Creates a backend for the user with this reference. If it is called again for the same user, the data of the earlier
    ///     backend has to be there, as after a restart of the app. The backends of one user are never used at the same time.
    package func check(makeBackend: (_ subject: String) async throws -> any FHIRScheduler.Backend) async throws {
        switch self {
        case .changesAreVisibleAtOnce: try await Self.checkVisibility(of: makeBackend("Patient/x"))
        case .refusedChangesHaveNoEffect: try await Self.checkRefusals(of: makeBackend("Patient/x"))
        case .everySubscriberGetsSnapshots: try await Self.checkSubscribers(of: makeBackend("Patient/x"))
        case .dataSurvivesARestart: try await Self.checkRestart(makeBackend)
        case .usersAreSeparated: try await Self.checkUsers(makeBackend)
        case .simultaneousCalls: try await Self.checkSimultaneousCalls(of: makeBackend("Patient/x"))
        case .schedulerWorks: try await Self.checkScheduler(with: makeBackend("Patient/x"))
        }
    }
}


// MARK: Resources

@available(iOS 18, macOS 15, watchOS 11, *)
extension BackendContract {
    /// The revision that the changes in the checks belong to.
    package static let revision = FHIRScheduler.TaskSetRevision(set: "https://example.org/set", run: 1, revision: 2)
    /// The id of the changes that end versions in the checks.
    package static let change = "7a1f3c52-9d0e-4b7c-8a64-2f5e1b9c3d70"

    /// A version with a field and an extension that the scheduler doesn't know.
    package static func version(_ id: String, title: String = "Title", subject: String = "Patient/x") throws -> ServiceRequest {
        let json = #"""
        {
            "resourceType": "ServiceRequest", "id": "\#(id)", "status": "active", "intent": "order", "priority": "urgent", "code": {"text": "\#(title)"},
            "extension": [{"url": "https://example.org/unknown", "valueDecimal": 1.5}],
            "identifier": [{"system": "https://example.org/tasks", "value": "x"}], "subject": {"reference": "\#(subject)"},
            "occurrenceTiming": {"repeat": {"boundsPeriod": {"start": "2027-01-04"}, "frequency": 1, "period": 1, "periodUnit": "d"}},
            "authoredOn": "2027-01-04T08:00:00.120+05:30"
        }
        """#
        return try JSONDecoder().decode(ServiceRequest.self, from: Data(json.utf8))
    }

    /// A completion of the task from ``version(_:title:subject:)``.
    package static func completion(_ id: String, status: TaskStatus = .completed) throws -> ModelsR4.Task {
        let json = #"""
        {
            "resourceType": "Task", "id": "\#(id)", "status": "\#(status.rawValue)", "intent": "order", "for": {"reference": "Patient/x"},
            "extension": [{
                "url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-occurrence",
                "extension": [{"url": "date", "valueDate": "2027-01-04"}]
            }],
            "focus": {"reference": "ServiceRequest/a", "identifier": {"system": "https://example.org/tasks", "value": "x"}},
            "executionPeriod": {"end": "2027-01-04T09:12:05+01:00"},
            "authoredOn": "2027-01-04T09:12:05+01:00", "lastModified": "2027-01-04T09:12:05+01:00"
        }
        """#
        return try JSONDecoder().decode(ModelsR4.Task.self, from: Data(json.utf8))
    }

    /// The ids and the status of all resources, such as `a active`.
    package static func summary(_ snapshot: FHIRScheduler.Snapshot) -> [String] {
        let versions = snapshot.serviceRequests.map { "\($0.id?.value?.string ?? "") \($0.status.value?.rawValue ?? "")" }
        let tasks = snapshot.tasks.map { "\($0.id?.value?.string ?? "") \($0.status.value?.rawValue ?? "")" }
        return (versions + tasks).sorted()
    }
}


// MARK: Checks

@available(iOS 18, macOS 15, watchOS 11, *)
extension BackendContract {
    /// Waits until the server has confirmed or refused all changes.
    package static func confirmed(by backend: any FHIRScheduler.Backend) async throws -> FHIRScheduler.Snapshot {
        for await case .snapshot(let snapshot) in backend.updates where snapshot.isCaughtUp && snapshot.unconfirmed.isEmpty {
            return snapshot
        }
        throw CancellationError()
    }

    private static func checkVisibility(of backend: any FHIRScheduler.Backend) async throws {
        #expect(summary(try await backend.catchUp()).isEmpty)
        #expect(summary(try await backend.save([.create(try version("a"))])) == ["a active"])
        #expect(summary(try await backend.save([.complete(try completion("c"))])) == ["a active", "c completed"])
        let snapshot = try await backend.save([
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: revision, change: change),
            .create(try version("b"))
        ])
        #expect(summary(snapshot) == ["a revoked", "b active", "c completed"])
        #expect(summary(try await backend.catchUp()) == summary(snapshot))
        let voided = try await backend.save([.void(serviceRequest: "b", revision: revision, change: change)])
        #expect(summary(voided) == ["a revoked", "b entered-in-error", "c completed"])
        let undone = try await backend.save([.undo(task: "c", at: DateTime("2027-01-05T10:00:00+01:00"))])
        #expect(summary(undone) == ["a revoked", "b entered-in-error", "c entered-in-error"])
        let skipped = try await backend.save([.skip(try completion("d", status: .cancelled))])
        #expect(summary(skipped) == ["a revoked", "b entered-in-error", "c entered-in-error", "d cancelled"])
        let unskipped = try await backend.save([.undo(task: "d", at: DateTime("2027-01-05T10:00:00+01:00"))])
        #expect(summary(unskipped) == ["a revoked", "b entered-in-error", "c entered-in-error", "d entered-in-error"])
        #expect(unskipped.isCaughtUp)
        #expect(summary(try await confirmed(by: backend)) == summary(unskipped))
    }

    private static func checkRefusals(of backend: any FHIRScheduler.Backend) async throws {
        try await backend.save([.create(try version("a"))])
        try await backend.save([.create(try version("b"))])
        try await backend.save([.end(serviceRequest: "a", lastDay: "2027-02-01", revision: revision, change: change)])
        try await backend.save([.complete(try completion("c"))])
        try await backend.save([.undo(task: "c", at: DateTime("2027-01-05T10:00:00+01:00"))])
        let before = try await backend.catchUp()
        let refused: [[FHIRScheduler.Change]] = [
            [.create(try version("a", title: "Other"))],
            [.complete(try completion("c"))],
            [.skip(try completion("c", status: .cancelled))],
            [.end(serviceRequest: "a", lastDay: "2027-01-10", revision: revision, change: change)],
            [.void(serviceRequest: "a", revision: revision, change: change)],
            [.undo(task: "c", at: "2027-01-06T10:00:00+01:00")],
            [.end(serviceRequest: "missing", lastDay: "2027-01-10", revision: revision, change: change)],
            [.undo(task: "missing", at: "2027-01-06T10:00:00+01:00")],
            // A resource without an id could never be found again.
            [.create(try version(""))],
            // One change without an effect keeps the others from being stored (B9).
            [.create(try version("new")), .end(serviceRequest: "a", lastDay: "2027-01-10", revision: revision, change: change)],
            [.end(serviceRequest: "b", lastDay: "2027-01-10", revision: revision, change: change), .create(try version("a"))]
        ]
        var updates = backend.updates.makeAsyncIterator()
        for changes in refused {
            let snapshot = try await backend.save(changes)
            #expect(Set(snapshot.serviceRequests) == Set(before.serviceRequests))
            #expect(Set(snapshot.tasks) == Set(before.tasks))
            while let update = await updates.next() {
                if case .refused(let reported, _) = update {
                    #expect(reported == changes)
                    break
                }
            }
        }
    }

    private static func checkSubscribers(of backend: any FHIRScheduler.Backend) async throws {
        /// Waits for a snapshot with a version.
        func snapshot(with id: String, in updates: inout AsyncStream<FHIRScheduler.BackendUpdate>.Iterator) async -> FHIRScheduler.Snapshot? {
            while let update = await updates.next() {
                if case .snapshot(let snapshot) = update, summary(snapshot).contains("\(id) active") {
                    return snapshot
                }
            }
            return nil
        }
        // The first stream stays open while the second one is used.
        var first = backend.updates.makeAsyncIterator()
        try await backend.save([.create(try version("a"))])
        var second = backend.updates.makeAsyncIterator()
        let before = try #require(await snapshot(with: "a", in: &first))
        #expect(await snapshot(with: "a", in: &second) != nil)
        let saved = try await backend.save([.create(try version("b"))])
        for next in [await snapshot(with: "b", in: &first), await snapshot(with: "b", in: &second)] {
            #expect(next?.generation == saved.generation)
            #expect(saved.generation > before.generation)
        }
    }

    private static func checkRestart(_ makeBackend: (String) async throws -> any FHIRScheduler.Backend) async throws {
        let before = try await { (backend: any FHIRScheduler.Backend) in
            try await backend.save([.create(try version("a", title: "Line 1\\nLine 2 — ü \\u2028"))])
            try await backend.save([
                .create(try version("b")),
                .end(serviceRequest: "a", lastDay: "2027-02-01", revision: revision, change: change)
            ])
            return try await backend.save([.complete(try completion("c"))])
        }(try await makeBackend("Patient/x"))
        let after = try await makeBackend("Patient/x").catchUp()
        #expect(summary(after) == ["a revoked", "b active", "c completed"])
        #expect(Set(after.serviceRequests) == Set(before.serviceRequests))
        #expect(Set(after.tasks) == Set(before.tasks))
        #expect(after.undecodable.isEmpty)
    }

    private static func checkUsers(_ makeBackend: (String) async throws -> any FHIRScheduler.Backend) async throws {
        try await makeBackend("Patient/1").save([.create(try version("a", subject: "Patient/1"))])
        #expect(try await makeBackend("Patient/2").catchUp().serviceRequests.isEmpty)
        #expect(try await makeBackend("Patient/1").catchUp().serviceRequests.count == 1)
    }

    private static func checkSimultaneousCalls(of backend: any FHIRScheduler.Backend) async throws {
        try await backend.save([.create(try version("a"))])
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                let change = FHIRScheduler.Change.complete(try completion("c\(index)"))
                group.addTask {
                    let snapshot = try await backend.save([change])
                    #expect(snapshot.tasks.contains { "Task/" + ($0.id?.value?.string ?? "") == change.reference })
                }
            }
            for _ in 0..<10 {
                group.addTask {
                    _ = try await backend.catchUp()
                }
            }
            // Only one of these can have an effect.
            for day in 1...9 {
                let ending = FHIRScheduler.Change.end(serviceRequest: "a", lastDay: try #require(LocalDate("2027-02-0\(day)")), revision: revision, change: change)
                group.addTask {
                    try await backend.save([ending])
                }
            }
            try await group.waitForAll()
        }
        let snapshot = try await backend.catchUp()
        #expect(snapshot.tasks.count == 50)
        #expect(snapshot.serviceRequests.map(\.status.value) == [.revoked])
        #expect(snapshot.serviceRequests.first?.extension?.count == 2)
    }

    @MainActor
    private static func checkScheduler(with backend: any FHIRScheduler.Backend) async throws {
        func task(_ title: String) -> TaskDefinition {
            TaskDefinition(id: "bp", title: TaskDefinition.Text(title), schedule: .daily(at: "09:00"), completionPolicy: .anytime)
        }
        let set = "https://example.org/set"
        let today = LocalDate(.now)
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: backend)
        #expect(try await scheduler.register([task("One")], as: set, revision: 1) == .done)
        #expect(scheduler.occurrences(on: today).map(\.title.text) == ["One"])
        // A server has to confirm the first registration before the next one can run.
        while !scheduler.pendingChanges.isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
        #expect(try await scheduler.register([task("Two")], as: set, revision: 2) == .done)
        let occurrence = try #require(scheduler.occurrences(on: today).first)
        #expect(occurrence.title.text == "Two")
        let result = Reference(reference: "QuestionnaireResponse/1")
        #expect(try await scheduler.complete(occurrence, result: result).results == [result])
        #expect(scheduler.occurrence(occurrence.id)?.completions.count == 1)
        #expect(try await scheduler.undoCompletion(of: occurrence) == [result])
        #expect(scheduler.occurrence(occurrence.id)?.completions.isEmpty == true)
        while !scheduler.pendingChanges.isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
        #expect(await scheduler.refresh())
        #expect(try await scheduler.end(set, run: 1, on: today) == .done)
        #expect(scheduler.occurrences(on: today).isEmpty)
        #expect(scheduler.issues.isEmpty)
        scheduler.disconnect()
    }
}
