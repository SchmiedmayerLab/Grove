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

        private var backends: [String: CustomServerBackend] = [:]

        var isOnline: Bool {
            connection.isOnline
        }

        /// The file with the copy of what the server has.
        nonisolated var copy: URL {
            directory.appendingPathComponent("x/copy.json", isDirectory: false)
        }

        nonisolated init(server: TestServer) {
            connection = TestServer.Connection(to: server)
        }

        func setOnline(_ isOnline: Bool) {
            connection.isOnline = isOnline
        }

        func start() async -> any FHIRScheduler.Backend {
            await backend()
        }

        /// Creates the backend, as at the start of the app. An earlier one ends as if the app was killed.
        func backend(for user: String = "x") async -> CustomServerBackend {
            await backends[user]?.stop()
            let backend = CustomServerBackend(
                subject: "Patient/\(user)",
                server: connection.client(for: user),
                directory: directory.appendingPathComponent(user, isDirectory: true)
            ) { _ in .milliseconds(Int.random(in: 1...20)) }
            backends[user] = backend
            return backend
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

    private static let set = "https://example.org/set"
    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let today = LocalDate(.now)

    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private static func scheduler(_ backend: any FHIRScheduler.Backend) -> FHIRScheduler {
        FHIRScheduler(identifierSystem: "https://example.org/tasks", backend: backend)
    }

    /// Registers a task, and waits until the server has it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private static func register(_ revision: Int, with scheduler: FHIRScheduler) async throws {
        let task = TaskDefinition(id: "a", title: TaskDefinition.Text("\(revision)"), schedule: .daily(at: "09:00"), completionPolicy: .anytime)
        while try await scheduler.register([task], as: set, revision: revision) != .done {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
        try await confirm(scheduler)
        #expect(scheduler.occurrences(on: today).map(\.title.text) == ["\(revision)"])
    }

    /// Waits until the server has confirmed everything.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private static func confirm(_ scheduler: FHIRScheduler) async throws {
        while !scheduler.isCaughtUp || !scheduler.pendingChanges.isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
    }

    /// The ids and the status of everything that the server has.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func summary(of server: TestServer) async -> [String] {
        await server.resources(of: "x").values.map { "\($0["id"]?.text ?? "") \($0["status"]?.text ?? "")" }.sorted()
    }

    /// Waits for a snapshot.
    @available(iOS 18, macOS 15, watchOS 11, *)
    private func nextSnapshot(
        from updates: inout AsyncStream<FHIRScheduler.BackendUpdate>.Iterator,
        where isWanted: (FHIRScheduler.Snapshot) -> Bool
    ) async throws -> FHIRScheduler.Snapshot {
        while let update = await updates.next() {
            if case .snapshot(let snapshot) = update, isWanted(snapshot) {
                return snapshot
            }
        }
        throw CancellationError()
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: BackendContract.allCases)
    func contract(contract: BackendContract) async throws {
        let device = Device(server: TestServer(pageSize: 3))
        try await contract.check { subject in
            let user = String(subject.dropFirst("Patient/".count))
            device.connection.token = user
            return await device.backend(for: user)
        }
    }

    /// Requests and answers get lost, and devices are offline or restart in between.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 1...(ProcessInfo.processInfo.environment["GROVE_SCHEDULER_SIMULATIONS"].flatMap { UInt64($0) } ?? 40))
    func devicesAgreeInTheEnd(seed: UInt64) async throws {
        let server = TestServer(pageSize: 2)
        let devices = (0..<3).map { _ in Device(server: server) }
        for (index, device) in devices.enumerated() {
            device.connection.lose(requests: 10, answers: 30, seed: seed * 10 + UInt64(index))
        }
        try await SeveralDevices.checkRandomHistory(seed: seed, devices: devices)
    }

    /// The server has stored the changes, but the device doesn't know. It sends them again, also after a restart.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func lostAnswersDoNotMatter(restarts: Bool) async throws {
        let server = TestServer()
        let device = Device(server: server)
        device.connection.lose(answers: 100, of: "POST")
        var backend = await device.backend()
        var updates = backend.updates.makeAsyncIterator()
        try await backend.save([.create(try BackendContract.version("a"))])
        try await backend.save([.complete(try BackendContract.completion("c"))])
        while await server.log.filter({ $0 == "POST 200" }).count < 2 {
            try await _Concurrency.Task.sleep(for: .milliseconds(1))
        }
        #expect(await summary(of: server) == ["a active"])
        if restarts {
            backend = await device.backend()
            updates = backend.updates.makeAsyncIterator()
        }
        device.connection.lose()
        while let update = await updates.next() {
            if case .refused(_, let reason) = update {
                Issue.record("Refused: \(reason)")
            } else if case .snapshot(let snapshot) = update, !snapshot.tasks.isEmpty, snapshot.unconfirmed.isEmpty {
                #expect(BackendContract.summary(snapshot) == ["a active", "c completed"])
                break
            }
        }
        #expect(await summary(of: server) == ["a active", "c completed"])
    }

    /// The server has stored a completion, but the answer got lost. Before the device tries again, another one takes the completion back. The server refuses
    /// the second try then. The scheduler finds out that the first one has worked, so the app doesn't hear about it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    @Test(arguments: [false, true])
    func changeAfterALostAnswerIsNoIssue(restarts: Bool) async throws {
        let server = TestServer()
        let (first, second) = (Device(server: server), Device(server: server))
        var scheduler = Self.scheduler(await first.backend())
        try await Self.register(1, with: scheduler)
        let other = Self.scheduler(await second.backend())
        first.connection.lose(answers: 100, of: "POST")
        let completion = try await scheduler.complete(try #require(scheduler.occurrences(on: Self.today).first))
        while await server.resources()["Task/\(completion.id)"] == nil {
            try await _Concurrency.Task.sleep(for: .milliseconds(1))
        }
        first.setOnline(false)
        #expect(await other.refresh())
        try await other.undoCompletion(of: try #require(other.occurrences(on: Self.today).first))
        try await Self.confirm(other)
        if restarts {
            scheduler.disconnect()
            scheduler = Self.scheduler(await first.backend())
            // The scheduler connects when it's used for the first time.
            await scheduler.refresh()
        }
        first.connection.lose()
        first.setOnline(true)
        try await Self.confirm(scheduler)
        #expect(scheduler.issues.isEmpty)
        #expect(scheduler.occurrences(on: Self.today).map(\.completions.isEmpty) == [true])
        #expect(await summary(of: server).filter { $0.hasPrefix(completion.id) } == ["\(completion.id) entered-in-error"])
        [scheduler, other].forEach { $0.disconnect() }
    }

    /// The user leaves a study, but the request gets lost. Meanwhile, another device replaces the task. The new version has to end as well.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    @Test
    func replacedTaskStillEnds() async throws {
        let server = TestServer()
        let (first, second) = (Device(server: server), Device(server: server))
        let scheduler = Self.scheduler(await first.backend())
        try await Self.register(1, with: scheduler)
        let other = Self.scheduler(await second.backend())
        first.connection.lose(requests: 100, of: "POST")
        #expect(try await scheduler.end(Self.set, run: 1, on: Self.today) == .done)
        try await Self.register(2, with: other)
        #expect(await summary(of: server).filter { $0.hasSuffix(" active") }.count == 1)
        #expect(await scheduler.refresh())
        // The device doesn't know yet that its change came too late, so it sees the new version.
        #expect(scheduler.occurrences(on: Self.today.adding(days: 1)).count == 1)
        first.connection.lose()
        while !scheduler.occurrences(on: Self.today.adding(days: 1)).isEmpty {
            try await _Concurrency.Task.sleep(for: .milliseconds(5))
        }
        try await Self.confirm(scheduler)
        #expect(await !summary(of: server).contains { $0.hasSuffix(" active") })
        #expect(scheduler.issues.isEmpty)
        [scheduler, other].forEach { $0.disconnect() }
    }

    /// Another device was faster. The slow one learns why its change had no effect, and what is stored instead.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: SlowDevice.allCases)
    func refusalIsReportedWithWhatIsStored(slowDevice: SlowDevice) async throws {
        let server = TestServer()
        let (first, second) = (Device(server: server), Device(server: server))
        let fast = await first.backend()
        try await fast.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: fast)
        var slow = await second.backend()
        var updates = slow.updates.makeAsyncIterator()
        #expect(BackendContract.summary(try await nextSnapshot(from: &updates) { $0.isCaughtUp }) == ["a active"])
        await second.setOnline(slowDevice == .isOnline)
        try await fast.save([.void(serviceRequest: "a", revision: BackendContract.revision, change: BackendContract.change)])
        _ = try await BackendContract.confirmed(by: fast)
        let end = FHIRScheduler.Change.end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change)
        let changes = [end, .create(try BackendContract.version("b"))]
        #expect(BackendContract.summary(try await slow.save(changes)) == ["a revoked", "b active"])
        if slowDevice == .restarts {
            slow = await second.backend()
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
        let device = Device(server: TestServer())
        await device.setOnline(false)
        // At the first start, there is nothing. The scheduler has to know that this isn't an answer.
        var backend = await device.backend()
        var updates = backend.updates.makeAsyncIterator()
        let empty = try await nextSnapshot(from: &updates) { _ in true }
        #expect(!empty.isCaughtUp)
        #expect(BackendContract.summary(empty).isEmpty)
        await device.setOnline(true)
        try await backend.save([.create(try BackendContract.version("a"))])
        _ = try await nextSnapshot(from: &updates) { $0.isCaughtUp && $0.unconfirmed.isEmpty }
        await device.setOnline(false)
        backend = await device.backend()
        updates = backend.updates.makeAsyncIterator()
        let snapshot = try await nextSnapshot(from: &updates) { _ in true }
        #expect(BackendContract.summary(snapshot) == ["a active"])
        #expect(!snapshot.isCaughtUp)
    }

    /// The scheduler gets a snapshot when the connection is back, although nothing has changed (B7).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func returningConnectionIsReported() async throws {
        let device = Device(server: TestServer())
        let backend = await device.backend()
        var updates = backend.updates.makeAsyncIterator()
        _ = try await nextSnapshot(from: &updates) { $0.isCaughtUp }
        let before = try await backend.catchUp()
        await device.setOnline(false)
        await #expect(throws: TestServer.Connection.Lost.self) {
            try await backend.catchUp()
        }
        await device.setOnline(true)
        let after = try await nextSnapshot(from: &updates) { $0.generation > before.generation }
        #expect(after.isCaughtUp)
    }

    /// After a restart, the copy can't be read at first, for example because the device is locked. The tasks appear as soon as it can, without a connection.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func copyThatCannotBeReadAtFirstIsShownLater() async throws {
        let device = Device(server: TestServer())
        var backend = await device.backend()
        try await backend.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: backend)
        await device.setOnline(false)
        let copy = try Data(contentsOf: device.copy)
        try Data("locked".utf8).write(to: device.copy)
        backend = await device.backend()
        var updates = backend.updates.makeAsyncIterator()
        guard case .disconnected = await updates.next() else {
            Issue.record("The backend doesn't say that it can't read the copy.")
            return
        }
        #expect(try Data(contentsOf: device.copy) == Data("locked".utf8))
        try copy.write(to: device.copy)
        _ = try? await backend.catchUp()
        #expect(BackendContract.summary(try await nextSnapshot(from: &updates) { _ in true }) == ["a active"])
    }

    /// What was saved before anybody listened is there at once, also if the server doesn't answer.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func savedChangesAreShownWithoutTheServer() async throws {
        let client = TestServer.Connection(to: TestServer()).client()
        let backend = CustomServerBackend(subject: "Patient/x", server: client, directory: nil, isAutomatic: false)
        try await backend.save([.create(try BackendContract.version("a"))])
        var updates = backend.updates.makeAsyncIterator()
        let snapshot = try await nextSnapshot(from: &updates) { _ in true }
        #expect(BackendContract.summary(snapshot) == ["a active"])
        #expect(snapshot.unconfirmed == ["ServiceRequest/a"])
        #expect(!snapshot.isCaughtUp)
    }

    /// The status says everything, so a server doesn't have to send anything else.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func confirmationNeedsNoContent() async throws {
        let client = HTTPServerClient(user: "x") { "x" } send: { _ in HTTPServerClient.Response(status: 200) }
        let version = try LosslessJSONValue(encoding: try BackendContract.version("a"))
        try await client.store([CustomServerBackend.Write(resource: version, expectedStatuses: [])])
        // An answer without what was asked for isn't the same as "nothing is new".
        await #expect(throws: (any Error).self) {
            try await client.changes(after: nil)
        }
    }

    /// A snapshot of the last connection can still reach a stream that is opened in the same moment. The first one of the new connection has to replace it.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func newConnectionBeginsWithANewerSnapshot() async throws {
        let client = TestServer.Connection(to: TestServer()).client()
        let backend = CustomServerBackend(subject: "Patient/x", server: client, directory: nil, isAutomatic: false)
        var updates = backend.updates.makeAsyncIterator()
        let last = try await backend.catchUp()
        #expect(last.isCaughtUp)
        updates = backend.updates.makeAsyncIterator()
        // Both streams were open for a moment, so this is still the same connection.
        #expect(try await nextSnapshot(from: &updates) { _ in true }.isCaughtUp)
        updates = AsyncStream { $0.finish() }.makeAsyncIterator()
        updates = backend.updates.makeAsyncIterator()
        let first = try await nextSnapshot(from: &updates) { _ in true }
        #expect(!first.isCaughtUp)
        #expect(first.generation > last.generation)
    }

    /// An app can close a backend and open it again later. It must not take what it knows from earlier for the current state (B3).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func openingAgainAsksTheServer() async throws {
        let server = TestServer()
        let (first, second) = (Device(server: server), Device(server: server))
        let backend = await first.backend()
        // This request isn't a part of a connection, because nobody listens.
        #expect(try await backend.catchUp().isCaughtUp)
        let other = await second.backend()
        try await other.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: other)
        for id in ["b", "c"] {
            var updates = backend.updates.makeAsyncIterator()
            let snapshot = try await nextSnapshot(from: &updates) { $0.isCaughtUp }
            #expect(BackendContract.summary(snapshot) == (id == "b" ? ["a active"] : ["a active", "b active"]))
            try await other.save([.create(try BackendContract.version(id))])
            _ = try await BackendContract.confirmed(by: other)
            // This closes the stream, and the next one is opened right away.
            updates = AsyncStream { $0.finish() }.makeAsyncIterator()
        }
    }

    /// Nobody sends anything for a user who has signed out, and a refusal waits until somebody listens.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func refusalWaitsUntilSomeoneListens() async throws {
        let server = TestServer()
        await server.refuse { _ in true }
        let device = Device(server: server)
        let backend = await device.backend()
        let changes = [FHIRScheduler.Change.complete(try BackendContract.completion("c"))]
        #expect(try await backend.save(changes).unconfirmed == ["Task/c"])
        // Longer than the backend would wait before it tries again.
        try await _Concurrency.Task.sleep(for: .milliseconds(50))
        #expect(await server.log.isEmpty)
        await #expect(throws: (any Error).self) {
            try await backend.exchange()
        }
        #expect(await server.log.last { $0.hasPrefix("POST") } == "POST 409")
        #expect(try await backend.catchUp().unconfirmed == ["Task/c"])
        for await case .refused(let refused, _) in await device.backend().updates {
            #expect(refused == changes)
            break
        }
    }

    /// The user completes a task and takes that back while the device is offline. A wrong clock doesn't change the order.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func unsentCallsStayInTheirOrder() async throws {
        let server = TestServer()
        let device = Device(server: server)
        await device.setOnline(false)
        var backend = await device.backend()
        try await backend.save([.complete(try BackendContract.completion("c"))])
        try await backend.save([.undo(task: "c", at: DateTime("2027-01-05T10:00:00+01:00"))])
        backend = await device.backend()
        await device.setOnline(true)
        #expect(BackendContract.summary(try await backend.catchUp()) == ["c entered-in-error"])
        #expect(BackendContract.summary(try await BackendContract.confirmed(by: backend)) == ["c entered-in-error"])
        #expect(await summary(of: server) == ["c entered-in-error"])
    }

    /// Only what is new is sent, and the device sees a call of another one completely or not at all.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func pagesAreShownTogether() async throws {
        let server = TestServer(pageSize: 1)
        let (first, second) = (Device(server: server), Device(server: server))
        let writer = await first.backend()
        try await writer.save([.create(try BackendContract.version("a")), .create(try BackendContract.version("z"))])
        _ = try await BackendContract.confirmed(by: writer)
        let reader = await second.backend()
        var updates = reader.updates.makeAsyncIterator()
        _ = try await nextSnapshot(from: &updates) { $0.isCaughtUp }
        try await writer.save([
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change),
            .create(try BackendContract.version("b")),
            .complete(try BackendContract.completion("c"))
        ])
        _ = try await BackendContract.confirmed(by: writer)
        let numberOfRequests = await server.log.count
        _ = try await reader.catchUp()
        let snapshot = try await nextSnapshot(from: &updates) { BackendContract.summary($0) != ["a active", "z active"] }
        #expect(BackendContract.summary(snapshot) == ["a revoked", "b active", "c completed", "z active"])
        // One request for each of the three new resources, and none for the one that the device has already.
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
        let device = Device(server: server)
        let backend = await device.backend()
        _ = try await backend.catchUp()
        try await backend.save([.undo(task: "c", at: DateTime("2027-01-05T10:00:00.5-03:30"))])
        _ = try await BackendContract.confirmed(by: backend)
        var expected = json
        expected["status"] = .string("entered-in-error")
        expected["lastModified"] = .string("2027-01-05T10:00:00.5-03:30")
        #expect(await server.resources(of: "x")["Task/c"] == expected)
    }

    /// The server was restored from a backup, which doesn't have the newest resource, or all data of the user was deleted.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: [false, true])
    func unknownCursorLoadsEverythingAgain(isDeleted: Bool) async throws {
        let server = TestServer(pageSize: 1)
        let device = Device(server: server)
        var backend = await device.backend()
        try await backend.save([.create(try BackendContract.version("a"))])
        try await backend.save([.create(try BackendContract.version("b"))])
        _ = try await BackendContract.confirmed(by: backend)
        let backup = isDeleted ? [:] : await server.resources()
        try await backend.save([.create(try BackendContract.version("c"))])
        _ = try await BackendContract.confirmed(by: backend)
        await server.restore(backup, for: "x")
        #expect(BackendContract.summary(try await backend.catchUp()) == (isDeleted ? [] : ["a active", "b active"]))
        backend = await device.backend()
        #expect(BackendContract.summary(try await backend.catchUp()) == (isDeleted ? [] : ["a active", "b active"]))
    }

    /// The changes of a user never end up with another one, also if the app passes the wrong token (B8).
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func wrongTokenStoresNothing() async throws {
        let server = TestServer()
        let device = Device(server: server)
        let backend = await device.backend()
        var updates = backend.updates.makeAsyncIterator()
        _ = try await nextSnapshot(from: &updates) { $0.isCaughtUp }
        // The device has nothing to ask for, so it sends the change right away.
        device.connection.token = "y"
        try await backend.save([.create(try BackendContract.version("a"))])
        while let update = await updates.next() {
            if case .disconnected(let reason) = update {
                #expect(reason.contains("token"))
                break
            }
        }
        #expect(await server.log.contains("POST 403"))
        #expect(await server.resources(of: "x").isEmpty)
        #expect(await server.resources(of: "y").isEmpty)
        // The change is still there, and is sent when the scheduler tries again.
        device.connection.token = "x"
        #expect(BackendContract.summary(try await backend.catchUp()) == ["a active"])
        _ = try await nextSnapshot(from: &updates) { $0.unconfirmed.isEmpty }
        #expect(await summary(of: server) == ["a active"])
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func deviceWaitsLongerAfterEveryFailure() {
        #expect((1...4).map(CustomServerBackend.delay) == [.seconds(2), .seconds(4), .seconds(8), .seconds(16)])
        #expect([9, 62, 63, 64, 1000].map(CustomServerBackend.delay) == Array(repeating: .seconds(300), count: 5))
    }

    /// A server can have rules of its own.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func serverCanRefuseAnything() async throws {
        let server = TestServer()
        await server.refuse { if case .skip = $0 { true } else { false } }
        let device = Device(server: server)
        let backend = await device.backend()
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
