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

    /// Waits until an update has what a test is looking for.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func update<Result>(
        of backend: any SchedulerBackend,
        while action: () async throws -> Void = {},
        where condition: (SchedulerBackendUpdate) throws -> Result?
    ) async throws -> Result {
        var updates = backend.updates().makeAsyncIterator()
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
        of backend: any SchedulerBackend,
        while action: () async throws -> Void = {},
        where condition: (SchedulerSnapshot) -> Bool
    ) async throws -> SchedulerSnapshot {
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
        let connection = backend.updates()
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
        _ = try await Device().backend(for: user).save([.create(try BackendContract.version("a"))])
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
        let updates = backend.updates()
        let caughtUp = try await backend.catchUp()
        try await device.goOffline()
        await #expect(throws: (any Error).self) {
            try await backend.catchUp()
        }
        let offline = try await backend.save([.complete(try BackendContract.completion("c"))])
        #expect(offline.number > caughtUp.number)
        try await device.goOnline()
        for await case .snapshot(let snapshot) in updates where snapshot.number > offline.number && snapshot.unconfirmed.isEmpty {
            break
        }
        _ = try await backend.catchUp()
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
        let firstCall: [SchedulerChange] = [
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision),
            .create(try BackendContract.version("b", title: "First"))
        ]
        let secondCall: [SchedulerChange] = [
            .end(serviceRequest: "a", lastDay: "2027-03-01", revision: BackendContract.revision),
            .create(try BackendContract.version("b", title: "Second"))
        ]
        _ = try await one.save(firstCall)
        _ = try await other.save(secondCall)
        _ = try await snapshot(of: one, while: first.goOnline) { $0.unconfirmed.isEmpty }
        let refused = try await update(of: other, while: second.goOnline) { update in
            if case .problem(.refused(let changes, _)) = update { changes } else { nil }
        }
        #expect(refused == secondCall)
        let (state, otherState) = (try await one.catchUp(), try await other.catchUp())
        #expect(Set(state.serviceRequests) == Set(otherState.serviceRequests))
        #expect(state.serviceRequests.first { $0.id == "b" }?.code?.text == "First")
        #expect(state.serviceRequests.first { $0.id == "a" }?.extension?.count == 2)
    }

    // MARK: Refused changes

    /// The report comes before the snapshot that shows what is really stored.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusedChangeIsReportedAndTakenBack() async throws {
        let backend = try Device().backend(for: "readonly" + user)
        _ = try await backend.catchUp()
        let changes = [SchedulerChange.complete(try BackendContract.completion("c"))]
        var wasRefused = false
        try await update(of: backend) {
            let saved = try await backend.save(changes)
            #expect(BackendContract.summary(saved) == ["c completed"])
        } where: { update -> Void? in
            switch update {
            case .problem(.refused(let refused, _)):
                #expect(refused == changes)
                wasRefused = true
                return nil
            case .snapshot(let snapshot):
                return wasRefused && snapshot.tasks.isEmpty && snapshot.unconfirmed.isEmpty ? () : nil
            case .problem(.disconnected(let reason)):
                Issue.record("\(reason)")
                return ()
            }
        }
    }

    /// Firestore says nothing about changes from an earlier start of the app that the server refuses. The backend has to notice this itself.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [true, false])
    func changeThatWasRefusedAfterARestartIsReported(isAllowed: Bool) async throws {
        let user = isAllowed ? user : "readonly" + user
        let device = try Device()
        let changes = [SchedulerChange.complete(try BackendContract.completion("c"))]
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
        var refused: [[SchedulerChange]] = []
        let snapshot = try await update(of: backend) { update -> SchedulerSnapshot? in
            switch update {
            case .problem(.refused(let changes, _)):
                refused.append(changes)
                return nil
            case .snapshot(let snapshot):
                return snapshot.isCaughtUp && snapshot.unconfirmed.isEmpty ? snapshot : nil
            case .problem(.disconnected(let reason)):
                Issue.record("\(reason)")
                return SchedulerSnapshot(number: 0)
            }
        }
        #expect(BackendContract.summary(snapshot) == (isAllowed ? ["c completed"] : []))
        #expect(refused == (isAllowed ? [] : [changes]))
        // It is reported only once.
        #expect(try UnconfirmedCalls(user: "grovefirebaseuitests/testUsers/\(user)", directory: device.directory).all().isEmpty)
    }

    /// An app that has forgotten the security rules must not look as if there was no data.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func missingRulesCloseTheConnection() async throws {
        let backend = try Device().backend(for: "unreadable" + user)
        let reason = try await update(of: backend) { update in
            if case .problem(.disconnected(let reason)) = update { reason } else { nil }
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
        _ = try await backend.save([.end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision)])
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
                {"url": "set", "valueUri": "https://example.org/set"}, {"url": "run", "valuePositiveInt": 1}, {"url": "revision", "valueUnsignedInt": 2}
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
