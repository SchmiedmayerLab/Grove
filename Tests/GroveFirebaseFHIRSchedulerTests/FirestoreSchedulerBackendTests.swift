//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FirebaseFirestore
import Foundation
@testable import GroveFHIRContract
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
@testable import GroveFirebaseFHIRScheduler
import ModelsR4
import Synchronization
import Testing


@Suite(.enabled(if: FirestoreEmulator.isRunning, "These tests need the Firestore emulator."), .timeLimit(.minutes(1)))
struct FirestoreSchedulerBackendTests {
    private let user = UUID().uuidString

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: BackendContract.allCases)
    func contract(contract: BackendContract) async throws {
        let device = try Device()
        try await contract.check { subject in
            try await device.restart()
            return device.backend(for: user + subject.replacing("/", with: "-"))
        }
    }

    /// All devices and platforms have to use the same reference to the user, because the ids of the tasks depend on it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func defaultSubject() throws {
        let user = try Device().firestore.document("users/1234")
        #expect(FirestoreSchedulerBackend(user: user).subject == "Patient/1234")
    }

    /// Waits until an update has what a test is looking for.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func update<Result>(
        of backend: any FHIRScheduler.Backend,
        while action: () async throws -> Void = {},
        where condition: (FHIRScheduler.BackendUpdate) throws -> Result?
    ) async throws -> Result {
        var updates = backend.updates.makeAsyncIterator()
        try await action()
        while let update = await updates.next() {
            if let result = try condition(update) {
                return result
            }
        }
        throw CancellationError()
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private func snapshot(
        of backend: any FHIRScheduler.Backend,
        while action: () async throws -> Void = {},
        where condition: (FHIRScheduler.Snapshot) -> Bool
    ) async throws -> FHIRScheduler.Snapshot {
        try await update(of: backend, while: action) { update in
            guard case .snapshot(let snapshot) = update, condition(snapshot) else {
                return nil
            }
            return snapshot
        }
    }

    // MARK: Several devices

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func devicesShareTheirState() async throws {
        let (first, second) = (try Device().backend(for: user), try Device().backend(for: user))
        _ = try await snapshot(of: second) {
            _ = try await first.save([.create(try BackendContract.version("a"))])
        } where: {
            BackendContract.summary($0) == ["a active"] && $0.isCaughtUp
        }
        _ = try await snapshot(of: first) {
            _ = try await second.save([.complete(try BackendContract.completion("c"))])
        } where: {
            BackendContract.summary($0) == ["a active", "c completed"]
        }
        // The resources arrive exactly as they were written.
        let (one, other) = (try await first.catchUp(), try await second.catchUp())
        #expect(Set(one.serviceRequests) == [try BackendContract.version("a")])
        #expect(Set(other.tasks) == [try BackendContract.completion("c")])
    }

    /// Everything works offline, and the changes arrive later.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changesAreSentWhenTheDeviceIsOnlineAgain() async throws {
        let (device, other) = (try Device(), try Device().backend(for: user))
        let backend = device.backend(for: user)
        // The backend stays connected as long as someone listens to it.
        let connection = backend.updates
        defer {
            withExtendedLifetime(connection) {}
        }
        _ = try await backend.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: backend)
        try await device.goOffline()
        let offline = try await backend.save([.complete(try BackendContract.completion("c"))])
        #expect(BackendContract.summary(offline) == ["a active", "c completed"])
        #expect(offline.unconfirmed == ["Task/c"])
        #expect(offline.isCaughtUp)
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
        #expect(BackendContract.summary(try await other.catchUp()) == ["a active"])
        _ = try await snapshot(of: backend, while: device.goOnline) { $0.unconfirmed.isEmpty }
        #expect(BackendContract.summary(try await other.catchUp()) == ["a active", "c completed"])
    }

    /// Without a cache, a device that starts offline knows nothing, and must not claim that it does (B3).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func firstStartOfflineIsNotCaughtUp() async throws {
        let other = try Device().backend(for: user)
        _ = try await other.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: other)
        let device = try Device()
        try await device.goOffline()
        let backend = device.backend(for: user)
        let empty = try await snapshot(of: backend) { _ in true }
        #expect(!empty.isCaughtUp)
        #expect(empty.serviceRequests.isEmpty)
        // A lost connection that comes back is reported (B7).
        let snapshot = try await snapshot(of: backend, while: device.goOnline) { $0.isCaughtUp }
        #expect(BackendContract.summary(snapshot) == ["a active"])
    }

    /// A connection that comes back is reported even if nothing has changed (B7), because task sets can be waiting for it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func returningConnectionIsReported() async throws {
        let device = try Device()
        let backend = device.backend(for: user)
        var updates = backend.updates.makeAsyncIterator()
        _ = try await backend.catchUp()
        try await device.goOffline()
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
        // Everything that was reported before is behind this change, which has no effect.
        let offline = try await backend.save([.undo(task: "missing", at: "2027-01-05T10:00:00+01:00")])
        while case .some(let update) = await updates.next() {
            if case .snapshot(let snapshot) = update, snapshot.generation == offline.generation {
                break
            }
        }
        try await device.goOnline()
        guard case .snapshot(let snapshot) = await updates.next() else {
            Issue.record("The first update isn't a snapshot.")
            return
        }
        #expect(snapshot.generation > offline.generation)
        #expect(BackendContract.summary(snapshot).isEmpty)
        // Now the server can be reached.
        _ = try await backend.catchUp()
    }

    /// The local cache doesn't know everything if it is only in memory. Nothing may disappear because of it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func dataStaysWhileTheDeviceIsOffline(hasPersistentCache: Bool) async throws {
        let device = try Device(hasPersistentCache: hasPersistentCache)
        let backend = device.backend(for: user)
        let connection = backend.updates
        defer {
            withExtendedLifetime(connection) {}
        }
        _ = try await backend.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: backend)
        // The connection breaks while the backend asks the server.
        for _ in 0..<20 {
            _ = try await backend.catchUp()
            // The backend must not know yet that the device is offline, so this doesn't wait for it.
            async let isOffline: Void = device.goOffline()
            _ = try? await backend.catchUp()
            try await isOffline
            let snapshot = try await backend.save([.undo(task: "missing", at: "2027-01-05T10:00:00+01:00")])
            #expect(BackendContract.summary(snapshot) == ["a active"])
            try await device.goOnline()
        }
        try await device.goOffline()
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
        let snapshot = try await backend.save([.complete(try BackendContract.completion("c"))])
        #expect(BackendContract.summary(snapshot) == ["a active", "c completed"])
    }

    /// If the server doesn't let the user read the data any more, the scheduler shows what it has, and connects again by itself.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    @MainActor
    func lostConnectionIsRestored() async throws {
        let device = try Device()
        let environment = FHIRScheduler.Environment(retryDelay: { _ in .milliseconds(50) })
        let scheduler = FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: device.backend(for: user), environment: environment)
        let task = TaskDefinition(id: "a", title: "Title", schedule: .daily(), completionPolicy: .anytime)
        #expect(try await scheduler.register([task], as: "https://example.org/set", revision: 1) == .done)
        while !scheduler.pendingChanges.isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
        try await FirestoreEmulator.write(#"{"isLocked": {"booleanValue": true}}"#, to: "testUsers/\(user)")
        #expect(await !scheduler.refresh())
        #expect(scheduler.occurrences(on: LocalDate(.now)).count == 1)
        #expect(scheduler.isCaughtUp)
        while scheduler.issues.isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
        #expect(scheduler.occurrences(on: LocalDate(.now)).count == 1)
        #expect(scheduler.isCaughtUp)
        try await FirestoreEmulator.write(nil, to: "testUsers/\(user)")
        while !scheduler.issues.isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
        #expect(scheduler.occurrences(on: LocalDate(.now)).count == 1)
        scheduler.disconnect()
    }

    /// While both devices are offline, neither can know that the other one was faster. The security rules decide.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func laterDeviceDoesNotOverwriteTheFirstOne() async throws {
        let (first, second) = (try Device(), try Device())
        let (one, other) = (first.backend(for: user), second.backend(for: user))
        _ = try await one.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: one)
        _ = try await other.catchUp()
        try await first.goOffline()
        try await second.goOffline()
        let firstCall: [FHIRScheduler.Change] = [
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change),
            .create(try BackendContract.version("b", title: "First"))
        ]
        let secondCall: [FHIRScheduler.Change] = [
            .end(serviceRequest: "a", lastDay: "2027-03-01", revision: BackendContract.revision, change: BackendContract.change),
            .create(try BackendContract.version("b", title: "Second"))
        ]
        _ = try await one.save(firstCall)
        _ = try await other.save(secondCall)
        _ = try await snapshot(of: one, while: first.goOnline) { $0.unconfirmed.isEmpty }
        let refused = try await update(of: other, while: second.goOnline) { update in
            if case .refused(let changes, _) = update { changes } else { nil }
        }
        #expect(refused == secondCall)
        let (state, otherState) = (try await one.catchUp(), try await other.catchUp())
        #expect(Set(state.serviceRequests) == Set(otherState.serviceRequests))
        #expect(state.serviceRequests.first { $0.id == "b" }?.code?.text == "First")
        #expect(state.serviceRequests.first { $0.id == "a" }?.extension?.count == 2)
    }

    // MARK: Refused changes

    /// If two devices undo a completion at the same time, one of them is refused. The change of the other one can arrive later than the refusal.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func snapshotAfterARefusalShowsTheChangeOfTheOtherDevice() async throws {
        let (first, second) = (try Device().backend(for: user), try Device().backend(for: user))
        // The backends stay connected as long as someone listens to them.
        let connections = [first.updates, second.updates]
        defer {
            withExtendedLifetime(connections) {}
        }
        for index in 0..<15 {
            let id = "c\(index)"
            _ = try await first.save([.complete(try BackendContract.completion(id))])
            _ = try await BackendContract.confirmed(by: first)
            _ = try await second.catchUp()
            // The streams are open before anything can be refused.
            let updates = [first.updates, second.updates]
            _ = try await first.save([.undo(task: id, at: "2027-01-05T10:00:00+01:00")])
            _ = try await second.save([.undo(task: id, at: "2027-01-05T11:00:00+01:00")])
            let isShown = try await withThrowingTaskGroup(of: Bool.self) { group in
                for updates in updates {
                    group.addTask {
                        try await isShownAfterRefusal(id, in: updates)
                    }
                }
                // Only one of them is refused.
                defer {
                    group.cancelAll()
                }
                return try await group.next()
            }
            #expect(isShown == true)
        }
    }

    /// Waits until a backend reports a refusal, and checks whether the next snapshot shows that a completion was undone.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func isShownAfterRefusal(_ id: String, in updates: AsyncStream<FHIRScheduler.BackendUpdate>) async throws -> Bool {
        var wasRefused = false
        for await update in updates {
            switch update {
            case .refused, .disconnected:
                wasRefused = true
            case .snapshot(let snapshot) where wasRefused:
                return BackendContract.summary(snapshot).contains("\(id) entered-in-error")
            case .snapshot:
                continue
            }
        }
        throw CancellationError()
    }

    /// The report comes before the snapshot that shows what is really stored.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedChangeIsReportedAndTakenBack() async throws {
        let backend = try Device().backend(for: "readonly" + user)
        _ = try await backend.catchUp()
        let changes = [FHIRScheduler.Change.complete(try BackendContract.completion("c"))]
        try await expectRefusal(of: changes, by: backend) {
            let saved = try await backend.save(changes)
            #expect(BackendContract.summary(saved) == ["c completed"])
        }
    }

    /// Firestore says nothing about changes from an earlier start of the app that the server refuses. The backend has to notice this itself.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func changeThatWasRefusedAfterARestartIsReported(isAllowed: Bool) async throws {
        let user = isAllowed ? user : "readonly" + user
        let device = try Device()
        let changes = [FHIRScheduler.Change.complete(try BackendContract.completion("c"))]
        try await { backend in
            _ = try await backend.catchUp()
            try await device.goOffline()
            _ = try await backend.save(changes)
        }(device.backend(for: user))
        // The app starts again without a connection first.
        try await device.restart(online: false)
        try await { backend in
            let snapshot = try await snapshot(of: backend) { _ in true }
            #expect(snapshot.unconfirmed == ["Task/c"])
            #expect(BackendContract.summary(snapshot) == ["c completed"])
        }(device.backend(for: user))
        try await device.restart()
        let backend = device.backend(for: user)
        if isAllowed {
            let snapshot = try await snapshot(of: backend) { $0.isCaughtUp && $0.unconfirmed.isEmpty }
            #expect(BackendContract.summary(snapshot) == ["c completed"])
        } else {
            try await expectRefusal(of: changes, by: backend)
        }
        // It isn't reported a second time.
        #expect(try device.unconfirmedCalls(of: user).isEmpty)
    }

    /// A refusal must not get lost if the user signs out or closes the app before anyone has heard of it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusalWaitsUntilSomeoneListens() async throws {
        let device = try Device()
        let changes = [FHIRScheduler.Change.complete(try BackendContract.completion("c"))]
        let first = device.backend(for: "readonly" + user)
        _ = try await first.save(changes)
        // Nobody listens to the first backend, so it keeps the change and says that the server hasn't confirmed it.
        for _ in 0..<10 {
            #expect(try await first.catchUp().unconfirmed == ["Task/c"])
            try await _Concurrency.Task.sleep(for: .milliseconds(50))
        }
        #expect(try device.unconfirmedCalls(of: "readonly" + user).count == 1)
        try await expectRefusal(of: changes, by: device.backend(for: "readonly" + user))
        #expect(try device.unconfirmedCalls(of: "readonly" + user).isEmpty)
    }

    /// If a completion and its undo are both refused, the later one counts until they are reported.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func laterOneOfTwoRefusedChangesIsShown() async throws {
        let device = try Device()
        let backend = device.backend(for: "readonly" + user)
        _ = try await backend.catchUp()
        try await device.goOffline()
        for index in 0..<10 {
            _ = try await backend.save([.complete(try BackendContract.completion("c\(index)"))])
            _ = try await backend.save([.undo(task: "c\(index)", at: "2027-01-05T10:00:00+01:00")])
        }
        try await device.goOnline()
        // Nobody listens to the backend, so nothing is reported. The answers for the calls arrive one after the other.
        let isAnswered = Mutex(false)
        let answers = _Concurrency.Task {
            defer {
                isAnswered.withLock { $0 = true }
            }
            try await device.firestore.waitForPendingWrites()
        }
        var numberOfChecks = 0
        while !isAnswered.withLock({ $0 }) || numberOfChecks < 20 {
            numberOfChecks += 1
            try _Concurrency.Task.checkCancellation()
            let snapshot = try await backend.save([])
            #expect(snapshot.tasks.count == 10)
            #expect(snapshot.tasks.allSatisfy { $0.status.value == .enteredInError })
            #expect(snapshot.unconfirmed.count == 10)
        }
        try await answers.value
        let collection = device.firestore.collection("testUsers/readonly\(user)/schedulerTasks")
        #expect(try await collection.getDocuments(source: .server).isEmpty)
    }

    /// Every database has its own queue of unsent writes. A call that waits in one of them is not refused because it is missing in the other one.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func databasesHaveTheirOwnLists() async throws {
        let device = try Device()
        try await device.goOffline()
        _ = try await device.backend(for: user).save([.complete(try BackendContract.completion("c"))])
        let other = try device.backend(for: user, database: "other")
        let connection = other.updates
        defer {
            withExtendedLifetime(connection) {}
        }
        #expect(try await other.catchUp().tasks.isEmpty)
        #expect(try await BackendContract.confirmed(by: other).tasks.isEmpty)
        #expect(try device.unconfirmedCalls(of: user).count == 1)
    }

    /// Waits for a report, and for the snapshot after it that shows what is really stored.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func expectRefusal(of changes: [FHIRScheduler.Change], by backend: any FHIRScheduler.Backend, while action: () async throws -> Void = {}) async throws {
        var wasRefused = false
        var isShown = false
        try await update(of: backend, while: action) { update -> Void? in
            switch update {
            case .refused(let refused, _):
                #expect(refused == changes)
                #expect(!wasRefused)
                wasRefused = true
                return nil
            case .snapshot(let snapshot):
                // The user must not see that the change was taken back before the app knows why.
                isShown = isShown || !snapshot.tasks.isEmpty
                #expect(wasRefused || !isShown || BackendContract.summary(snapshot) == ["c completed"])
                return wasRefused && snapshot.tasks.isEmpty && snapshot.unconfirmed.isEmpty ? () : nil
            case .disconnected(let reason):
                Issue.record("\(reason)")
                return ()
            }
        }
    }

    /// An app that has forgotten the security rules must not look as if there was no data.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func missingRulesCloseTheConnection() async throws {
        let backend = try Device().backend(for: "unreadable" + user)
        let reason = try await update(of: backend) { update in
            if case .disconnected(let reason) = update { reason } else { nil }
        }
        #expect(reason.contains("scheduler"))
        await #expect(throws: (any Error).self) {
            _ = try await backend.save([.create(try BackendContract.version("a"))])
        }
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
    }

    // MARK: Resources from servers

    /// A server can store fields that this version doesn't know. They survive when the scheduler ends the version (B6).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unknownFieldsAreKept() async throws {
        let extra = #"{"arrayValue": {"values": [{"nullValue": null}, {"doubleValue": 1.25}, {"mapValue": {"fields": {"a": {"booleanValue": true}}}}]}}"#
        try await FirestoreEmulator.write(
            #"""
            {
                "resourceType": {"stringValue": "ServiceRequest"}, "id": {"stringValue": "a"}, "status": {"stringValue": "active"},
                "intent": {"stringValue": "order"}, "future": \#(extra), "subject": {"mapValue": {"fields": {"reference": {"stringValue": "Patient/x"}}}},
                "occurrenceTiming": {"mapValue": {"fields": {"future": {"integerValue": "3"}, "repeat": {"mapValue": {"fields": {
                    "boundsPeriod": {"mapValue": {"fields": {"start": {"stringValue": "2027-01-04"}}}}, "frequency": {"integerValue": "1"},
                    "period": {"doubleValue": 1.0}, "periodUnit": {"stringValue": "d"}
                }}}}}}
            }
            """#,
            to: "testUsers/\(user)/schedulerServiceRequests/a"
        )
        let device = try Device()
        let backend = device.backend(for: user)
        // The schedule contains something that FHIR doesn't define, so the scheduler would leave it alone. The backend has to be careful anyway.
        #expect(try await backend.catchUp().undecodable.count == 1)
        _ = try await backend.save([.end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change)])
        _ = try await BackendContract.confirmed(by: backend)
        let document = try await device.firestore.document("testUsers/\(user)/schedulerServiceRequests/a").getDocument(source: .server)
        let json = try LosslessJSONValue(firestoreValue: try #require(document.data()))
        let expected = #"""
        {
            "resourceType": "ServiceRequest", "id": "a", "status": "revoked", "intent": "order", "future": [null, 1.25, {"a": true}],
            "subject": {"reference": "Patient/x"}, "occurrenceTiming": {
                "future": 3, "repeat": {"boundsPeriod": {"start": "2027-01-04", "end": "2027-02-01"}, "frequency": 1, "period": 1, "periodUnit": "d"}
            },
            "extension": [{"url": "https://grovealliance.org/fhir/scheduler/StructureDefinition/grove-scheduler-ended-by", "extension": [
                {"url": "set", "valueUri": "https://example.org/set"}, {"url": "run", "valuePositiveInt": 1}, {"url": "revision", "valueUnsignedInt": 2},
                {"url": "change", "valueId": "7a1f3c52-9d0e-4b7c-8a64-2f5e1b9c3d70"}
            ]}]
        }
        """#
        // The value of a number is kept, but not how it is written.
        #expect(json.isKept(as: try LosslessJSONValue(parsing: Data(expected.utf8))), "\(String(decoding: json.canonicalBytes(), as: UTF8.self))")
    }

    /// Documents that aren't FHIR resources are reported (R10), and one that is deleted disappears.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func invalidDocumentsAreReported() async throws {
        let backend = try Device().backend(for: user)
        let path = "testUsers/\(user)/schedulerTasks/"
        let start = #"{"resourceType": {"stringValue": "Task"}, "status": {"stringValue": "completed"}, "intent": {"stringValue": "order"}"#
        try await FirestoreEmulator.write(start + #", "id": {"stringValue": "a"}, "authoredOn": {"timestampValue": "2027-01-04T09:00:00Z"}}"#, to: path + "a")
        try await FirestoreEmulator.write(start + #", "id": {"stringValue": "other"}}"#, to: path + "b")
        try await FirestoreEmulator.write(start + "}", to: path + "c")
        try await FirestoreEmulator.write(start + #", "id": {"stringValue": "d"}}"#, to: path + "d")
        let snapshot = try await backend.catchUp()
        #expect(BackendContract.summary(snapshot) == ["d completed"])
        #expect(snapshot.undecodable.count == 3)
        #expect(snapshot.undecodable.contains { $0.reason.contains("Timestamp") })
        #expect(snapshot.undecodable.contains { $0.reason.contains("Task/other") })
        _ = try await self.snapshot(of: backend) {
            for id in ["a", "b", "c", "d"] {
                try await FirestoreEmulator.write(nil, to: path + id)
            }
        } where: {
            $0.undecodable.isEmpty && $0.tasks.isEmpty
        }
    }
}
