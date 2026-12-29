//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


import Foundation
import GroveFHIRContract
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
import ModelsR4
import Testing


/// Shows that the scheduler works with a custom server, as described in "Custom server" in `docs/fhir-scheduler/backends.md`.
@Suite(.timeLimit(.minutes(1)))
struct CustomServerTests {
    /// A device with its own copy of the data.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class Device: SeveralDevices.Device {
        nonisolated let connection: TestServer.Connection
        nonisolated let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        var isOnline: Bool {
            connection.isOnline
        }

        nonisolated init(server: TestServer) {
            connection = TestServer.Connection(to: server)
        }

        func setOnline(_ isOnline: Bool) {
            connection.isOnline = isOnline
        }

        func start() -> any FHIRScheduler.Backend {
            backend()
        }

        nonisolated func backend(for user: String = "x") -> CustomServerBackend {
            CustomServerBackend(
                subject: "Patient/\(user)",
                server: connection.client(for: user),
                directory: directory.appendingPathComponent(user, isDirectory: true)
            ) { _ in .milliseconds(Int.random(in: 1...20)) }
        }

        deinit {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Why a device doesn't know what another one has stored.
    enum SlowDevice: CaseIterable {
        case isOffline
        case restarts
        /// It has a connection, but nothing has told it to ask the server.
        case isOnline
    }

    /// The ids and the status of everything that the server has.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func summary(of server: TestServer) async -> [String] {
        await server.resources(of: "x").values.map { "\($0["id"]?.text ?? "") \($0["status"]?.text ?? "")" }.sorted()
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: BackendContract.allCases)
    func contract(contract: BackendContract) async throws {
        let device = Device(server: TestServer(pageSize: 3))
        try await contract.check { subject in
            let user = String(subject.dropFirst("Patient/".count))
            device.connection.token = user
            return device.backend(for: user)
        }
    }

    /// Requests and answers get lost, and devices are offline or restart in between.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 1...(ProcessInfo.processInfo.environment["GROVE_SCHEDULER_SIMULATIONS"].flatMap { UInt64($0) } ?? 40))
    func devicesAgreeInTheEnd(seed: UInt64) async throws {
        let server = TestServer(pageSize: 2)
        let devices = (0..<3).map { _ in Device(server: server) }
        for (index, device) in devices.enumerated() {
            device.connection.lose(requests: 10, answers: 20, confirmations: 50, seed: seed * 10 + UInt64(index))
        }
        try await SeveralDevices.checkRandomHistory(seed: seed, devices: devices)
    }

    /// The server has stored the changes, but the device doesn't know. It sends them again, also after a restart.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func lostAnswersDoNotMatter(restarts: Bool) async throws {
        let server = TestServer()
        let device = Device(server: server)
        device.connection.lose(confirmations: 100)
        var backend = device.backend()
        try await backend.save([.create(try BackendContract.version("a"))])
        try await backend.save([.complete(try BackendContract.completion("c"))])
        while await server.log.filter({ $0 == "POST 200" }).count < 2 {
            try await _Concurrency.Task.sleep(for: .milliseconds(1))
        }
        #expect(await summary(of: server) == ["a active"])
        if restarts {
            backend = device.backend()
        }
        var updates = backend.updates.makeAsyncIterator()
        device.connection.lose()
        while let update = await updates.next() {
            if case .refused(_, let reason) = update {
                Issue.record("Refused: \(reason)")
            } else if case .snapshot(let snapshot) = update, snapshot.unconfirmed.isEmpty, snapshot.isCaughtUp {
                #expect(BackendContract.summary(snapshot) == ["a active", "c completed"])
                break
            }
        }
        #expect(await summary(of: server) == ["a active", "c completed"])
    }

    /// The server has stored a completion, but the answer got lost. Before the device tries again, another one takes the completion back. The server refuses
    /// the second try then, but the first one had an effect, so there is nothing to report.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func changeAfterALostAnswerIsNotARefusal(restarts: Bool) async throws {
        let server = TestServer()
        let (first, second) = (Device(server: server), Device(server: server))
        var backend = first.backend()
        _ = try await backend.catchUp()
        var updates = backend.updates.makeAsyncIterator()
        first.connection.lose(confirmations: 100)
        try await backend.save([.create(try BackendContract.version("a")), .complete(try BackendContract.completion("c"))])
        while await server.resources().isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(1))
        }
        await first.setOnline(false)
        let other = second.backend()
        _ = try await other.catchUp()
        try await other.save([.undo(task: "c", at: DateTime("2027-01-05T10:00:00+01:00"))])
        _ = try await BackendContract.confirmed(by: other)
        if restarts {
            backend = first.backend()
            updates = backend.updates.makeAsyncIterator()
        }
        first.connection.lose()
        await first.setOnline(true)
        while let update = await updates.next() {
            if case .refused(_, let reason) = update {
                Issue.record("Refused: \(reason)")
            } else if case .snapshot(let snapshot) = update, snapshot.unconfirmed.isEmpty, !snapshot.tasks.isEmpty {
                #expect(BackendContract.summary(snapshot) == ["a active", "c entered-in-error"])
                break
            }
        }
    }

    /// Another device was faster. The slow one learns why its change had no effect, and what is stored instead.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: SlowDevice.allCases)
    func refusalIsReportedWithWhatIsStored(slowDevice: SlowDevice) async throws {
        let server = TestServer()
        let (first, second) = (Device(server: server), Device(server: server))
        let fast = first.backend()
        try await fast.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: fast)
        var slow = second.backend()
        #expect(BackendContract.summary(try await slow.catchUp()) == ["a active"])
        await second.setOnline(slowDevice == .isOnline)
        try await fast.save([.void(serviceRequest: "a", revision: BackendContract.revision, change: BackendContract.change)])
        _ = try await BackendContract.confirmed(by: fast)
        let end = FHIRScheduler.Change.end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change)
        let changes = [end, .create(try BackendContract.version("b"))]
        var updates = slow.updates.makeAsyncIterator()
        #expect(BackendContract.summary(try await slow.save(changes)) == ["a revoked", "b active"])
        if slowDevice == .restarts {
            slow = second.backend()
            updates = slow.updates.makeAsyncIterator()
        }
        await second.setOnline(true)
        var isRefused = false
        while let update = await updates.next() {
            if case let .refused(refused, reason) = update {
                #expect(refused == changes)
                #expect(reason.contains("ServiceRequest/a"))
                isRefused = true
            } else if case .snapshot(let snapshot) = update {
                guard !isRefused else {
                    #expect(BackendContract.summary(snapshot) == ["a entered-in-error"])
                    #expect(snapshot.unconfirmed.isEmpty)
                    break
                }
                // Until the refusal is reported, the change is still there, but unconfirmed.
                let isSaved = !snapshot.unconfirmed.isEmpty
                #expect(BackendContract.summary(snapshot) == (isSaved ? ["a revoked", "b active"] : ["a active"]))
                #expect(!isSaved || snapshot.unconfirmed == ["ServiceRequest/a", "ServiceRequest/b"])
            }
        }
        #expect(await summary(of: server) == ["a entered-in-error"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func dataIsThereWithoutAConnection() async throws {
        let server = TestServer()
        let device = Device(server: server)
        await device.setOnline(false)
        // At the first start, there is nothing. The scheduler has to know that this isn't an answer.
        var updates = device.backend().updates.makeAsyncIterator()
        guard case .snapshot(let empty) = await updates.next() else {
            Issue.record("There is no snapshot.")
            return
        }
        #expect(!empty.isCaughtUp)
        #expect(BackendContract.summary(empty).isEmpty)
        await device.setOnline(true)
        let backend = device.backend()
        try await backend.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: backend)
        await device.setOnline(false)
        let offline = device.backend()
        var later = offline.updates.makeAsyncIterator()
        guard case .snapshot(let snapshot) = await later.next() else {
            Issue.record("There is no snapshot.")
            return
        }
        #expect(BackendContract.summary(snapshot) == ["a active"])
        #expect(!snapshot.isCaughtUp)
        await #expect(throws: TestServer.Connection.Lost.self) {
            try await offline.catchUp()
        }
        // The scheduler gets a snapshot when the connection is back, although nothing has changed.
        await device.setOnline(true)
        while case .snapshot(let snapshot) = await later.next(), !snapshot.isCaughtUp {}
    }

    /// Only what is new is sent, and the device sees a call of another one completely or not at all.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func pagesAreShownTogether() async throws {
        let server = TestServer(pageSize: 1)
        let (first, second) = (Device(server: server), Device(server: server))
        let writer = first.backend()
        _ = try await writer.catchUp()
        try await writer.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: writer)
        let reader = second.backend()
        _ = try await reader.catchUp()
        try await writer.save([
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change),
            .create(try BackendContract.version("b")),
            .complete(try BackendContract.completion("c"))
        ])
        _ = try await BackendContract.confirmed(by: writer)
        let numberOfRequests = await server.log.count
        var updates = reader.updates.makeAsyncIterator()
        _ = try await reader.catchUp()
        while case .snapshot(let snapshot) = await updates.next() {
            let summary = BackendContract.summary(snapshot)
            #expect([["a active"], ["a revoked", "b active", "c completed"]].contains(summary))
            if summary.count == 3 {
                break
            }
        }
        // One request for each of the three resources, although there are four versions of them in total.
        #expect(await server.log.count == numberOfRequests + 3)
    }

    /// Fields that the scheduler doesn't know survive on the way to the server and back (B6).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unknownFieldsAreKept() async throws {
        let server = TestServer()
        let json = try LosslessJSONValue(parsing: Data(#"""
            {
                "resourceType": "Task", "id": "c", "status": "completed", "intent": "order", "for": {"reference": "Patient/x"}, "future": [1.50, null, {}],
                "authoredOn": "2027-01-04T09:12:05.10+01:00", "lastModified": "2027-01-04T09:12:05.10+01:00"
            }
            """#.utf8))
        await server.write(json, for: "x")
        let backend = Device(server: server).backend()
        _ = try await backend.catchUp()
        try await backend.save([.undo(task: "c", at: DateTime("2027-01-05T10:00:00.5-03:30"))])
        _ = try await BackendContract.confirmed(by: backend)
        var expected = json
        expected["status"] = .string("entered-in-error")
        expected["lastModified"] = .string("2027-01-05T10:00:00.5-03:30")
        #expect(await server.resources(of: "x")["Task/c"] == expected)
    }

    /// The server was restored from a backup, which doesn't have the newest resource.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unknownCursorLoadsEverythingAgain() async throws {
        let server = TestServer(pageSize: 1)
        let device = Device(server: server)
        let backend = device.backend()
        try await backend.save([.create(try BackendContract.version("a"))])
        try await backend.save([.create(try BackendContract.version("b"))])
        _ = try await BackendContract.confirmed(by: backend)
        let backup = await server.resources(of: "x")
        try await backend.save([.create(try BackendContract.version("c"))])
        _ = try await BackendContract.confirmed(by: backend)
        await server.restore(backup, for: "x")
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active", "b active"])
        #expect(BackendContract.summary(try await device.backend().catchUp()) == ["a active", "b active"])
    }

    /// The changes of a user never end up with another one, also if the app passes the wrong token (B8).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func wrongTokenStoresNothing() async throws {
        let server = TestServer()
        let device = Device(server: server)
        device.connection.token = "y"
        let backend = device.backend()
        var updates = backend.updates.makeAsyncIterator()
        try await backend.save([.create(try BackendContract.version("a"))])
        while let update = await updates.next() {
            if case .disconnected(let reason) = update {
                #expect(reason.contains("token"))
                break
            }
        }
        #expect(await server.resources(of: "x").isEmpty)
        #expect(await server.resources(of: "y").isEmpty)
        // The change is still there, and is sent when the scheduler tries again.
        device.connection.token = "x"
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
        _ = try await BackendContract.confirmed(by: backend)
        #expect(await summary(of: server) == ["a active"])
    }

    /// A server can have rules of its own.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func serverCanRefuseAnything() async throws {
        let server = TestServer()
        await server.refuse { if case .skip = $0 { true } else { false } }
        let backend = Device(server: server).backend()
        var updates = backend.updates.makeAsyncIterator()
        try await backend.save([.skip(try BackendContract.completion("c", status: .cancelled))])
        while let update = await updates.next() {
            if case .refused(_, let reason) = update {
                #expect(reason == "The rules of the server don't allow this.")
                break
            }
        }
        #expect(BackendContract.summary(try await BackendContract.confirmed(by: backend)).isEmpty)
    }
}
