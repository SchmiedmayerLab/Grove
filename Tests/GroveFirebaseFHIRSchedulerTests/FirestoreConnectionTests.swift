//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FirebaseFirestore
import Foundation
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
@testable import GroveFirebaseFHIRScheduler
import ModelsR4
import Network
import Testing


/// Stands between a device and the emulator, and can disturb their connection. Firestore isn't told about it, unlike with `disableNetwork()`.
@available(iOS 18, macOS 15, watchOS 11, *)
private actor Proxy {
    enum Mode {
        case works
        /// The connections stay open, but nothing arrives any more.
        case hangs
        /// The server receives everything, but its answers don't arrive. Only ``Proxy/reconnect()`` may end this.
        case losesAnswers
    }

    nonisolated private let listener: NWListener
    nonisolated private let newClients: AsyncStream<NWConnection>.Continuation
    private var mode = Mode.works
    private var connections: [NWConnection] = []
    /// Whether something has arrived while nothing is passed on.
    private(set) var isHoldingData = false

    /// What the device has to use instead of the address of the emulator.
    nonisolated var host: String {
        "127.0.0.1:\(listener.port?.rawValue ?? 0)"
    }

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        let (clients, newClients) = AsyncStream.makeStream(of: NWConnection.self)
        self.newClients = newClients
        listener.newConnectionHandler = { newClients.yield($0) }
        let states = AsyncStream { continuation in
            listener.stateUpdateHandler = { continuation.yield($0) }
        }
        listener.start(queue: .global())
        _ = await states.first { $0 == .ready }
        _Concurrency.Task { [weak self] in
            for await client in clients {
                await self?.connect(client)
            }
        }
    }

    nonisolated private static func receive(from connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }

    private func connect(_ client: NWConnection) {
        let address = (FirestoreEmulator.host ?? "").split(separator: ":").map(String.init)
        let server = NWConnection(host: .init(address[0]), port: .init(address[1]) ?? .any, using: .tcp)
        for connection in [client, server] {
            connection.start(queue: .global())
            connections.append(connection)
        }
        for (source, target, areAnswers) in [(client, server, false), (server, client, true)] {
            _Concurrency.Task { [weak self] in
                while let data = await Self.receive(from: source) {
                    while await self?.isHolding() == true {
                        try? await _Concurrency.Task.sleep(for: .milliseconds(5))
                    }
                    await self?.forward(data, to: target, areAnswers: areAnswers)
                }
                source.cancel()
                target.cancel()
            }
        }
    }

    /// Whether something that has arrived has to wait.
    private func isHolding() -> Bool {
        isHoldingData = isHoldingData || mode == .hangs
        return mode == .hangs
    }

    /// Passes on what one side has sent.
    private func forward(_ data: Data, to target: NWConnection, areAnswers: Bool) {
        if mode == .works || !areAnswers {
            target.send(content: data, completion: .idempotent)
        }
    }

    func change(to mode: Mode) {
        self.mode = mode
    }

    /// Ends all connections and works again. Firestore opens new ones.
    ///
    /// This has to be one step. If a connection passed on an answer after it has lost another one, Firestore would take it for the lost one and end the
    /// process. A real connection never does this.
    func reconnect() {
        for connection in connections {
            connection.cancel()
        }
        connections = []
        mode = .works
    }

    deinit {
        listener.cancel()
        newClients.finish()
        for connection in connections {
            connection.cancel()
        }
    }
}


/// Tests with a connection that breaks without Firestore being told about it, and that ends when nobody needs it.
@Suite(.enabled(if: FirestoreEmulator.isRunning, "These tests need the Firestore emulator."), .timeLimit(.minutes(1)))
struct FirestoreConnectionTests {
    /// A device whose connection breaks while it sends its changes. It takes turns between requests and answers that get lost.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class Phone: SeveralDevices.Device {
        private let user: String
        private let device: Device
        private let proxy: Proxy
        private var numberOfBreaks = 0
        private(set) var isOnline = true

        init(user: String) async throws {
            self.user = user
            device = try Device()
            proxy = try await Proxy()
            device.connect(through: proxy)
            // Without any data, Firestore would report nothing until it notices that the connection is broken.
            _ = try await device.backend(for: user).catchUp()
        }

        func setOnline(_ isOnline: Bool) async throws {
            self.isOnline = isOnline
            if isOnline {
                await proxy.reconnect()
            } else {
                numberOfBreaks += 1
                await proxy.change(to: numberOfBreaks.isMultiple(of: 2) ? .hangs : .losesAnswers)
            }
        }

        /// The user signs out and in again. `SeveralDevicesTests` restarts Firestore as well.
        func start() async throws -> any FHIRScheduler.Backend {
            device.backend(for: user, timeLimit: .milliseconds(500))
        }
    }

    private let user = UUID().uuidString

    /// Firestore can need most of a minute to notice that a connection doesn't work any more. The backend doesn't wait that long.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func hangingConnectionEndsWithAnError() async throws {
        let (proxy, device, other) = (try await Proxy(), try Device(), try Device().backend(for: user))
        device.connect(through: proxy)
        let backend = device.backend(for: user, timeLimit: .milliseconds(500))
        let connection = backend.updates
        defer {
            withExtendedLifetime(connection) {}
        }
        _ = try await backend.save([.create(try BackendContract.version("a"))])
        _ = try await BackendContract.confirmed(by: backend)
        await proxy.change(to: .hangs)
        await #expect(throws: FirestoreSchedulerBackend.Disconnected.self) {
            try await backend.catchUp()
        }
        // The user can go on as if the device was offline.
        let snapshot = try await backend.save([.complete(try BackendContract.completion("c"))])
        #expect(BackendContract.summary(snapshot) == ["a active", "c completed"])
        #expect(snapshot.unconfirmed == ["Task/c"])
        _ = try await other.save([.complete(try BackendContract.completion("d"))])
        _ = try await BackendContract.confirmed(by: other)
        await proxy.change(to: .works)
        var current: FHIRScheduler.Snapshot?
        for _ in 0..<50 where current == nil {
            current = try? await backend.catchUp()
        }
        #expect(current?.tasks.contains { $0.id == "d" } == true)
        #expect(BackendContract.summary(try await BackendContract.confirmed(by: backend)) == ["a active", "c completed", "d completed"])
    }

    /// Firestore sends a change again if it has never received an answer. The server has stored it already, and must accept it a second time.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func changeWhoseAnswerIsLostIsStoredOnce() async throws {
        let (proxy, device, other) = (try await Proxy(), try Device(), try Device().backend(for: user))
        device.connect(through: proxy)
        let backend = device.backend(for: user)
        let updates = backend.updates
        _ = try await backend.save([.create(try BackendContract.version("a"))])
        _ = try await backend.save([.complete(try BackendContract.completion("c"))])
        _ = try await BackendContract.confirmed(by: backend)
        await proxy.change(to: .losesAnswers)
        _ = try await backend.save([
            .end(serviceRequest: "a", lastDay: "2027-02-01", revision: BackendContract.revision, change: BackendContract.change),
            .create(try BackendContract.version("b"))
        ])
        _ = try await backend.save([.undo(task: "c", at: "2027-01-05T10:00:00+01:00")])
        _ = try await backend.save([.complete(try BackendContract.completion("d"))])
        // The other device shows when the server has stored everything.
        let expected = ["a revoked", "b active", "c entered-in-error", "d completed"]
        var stored: FHIRScheduler.Snapshot?
        for await case .snapshot(let snapshot) in other.updates where BackendContract.summary(snapshot) == expected {
            stored = snapshot
            break
        }
        #expect(try await backend.save([]).unconfirmed == ["ServiceRequest/a", "ServiceRequest/b", "Task/c", "Task/d"])
        await proxy.reconnect()
        for await update in updates {
            if case .snapshot(let snapshot) = update, snapshot.unconfirmed.isEmpty, BackendContract.summary(snapshot) == expected {
                break
            } else if case .refused(_, let reason) = update {
                Issue.record("The server has refused a change that it had stored already: \(reason)")
            }
        }
        #expect(try device.unconfirmedCalls(of: user).isEmpty)
        for snapshot in [try await backend.catchUp(), try await other.catchUp()] {
            #expect(BackendContract.summary(snapshot) == expected)
            #expect(Set(snapshot.serviceRequests) == stored.map { Set($0.serviceRequests) })
            #expect(Set(snapshot.tasks) == stored.map { Set($0.tasks) })
        }
    }

    /// Requests and answers get lost while the devices send several changes. In the end, both show the same.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 1...8)
    @MainActor
    func devicesAgreeAfterTheConnectionBreaks(seed: UInt64) async throws {
        try await SeveralDevices.checkRandomHistory(seed: seed, devices: [try await Phone(user: user), try await Phone(user: user)])
    }

    /// If nobody listens to the backend any more, for example because the user has signed out, it doesn't receive anything either.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func connectionClosesWhenNobodyListens() async throws {
        let (device, other) = (try Device(), try Device().backend(for: user))
        let backend = device.backend(for: user)
        _ = try await BackendContract.confirmed(by: backend)
        let tasks = device.firestore.collection("testUsers/\(user)/schedulerTasks")
        var isOpen = true
        // The connection closes a moment after the iteration has ended.
        for number in 1...20 where isOpen {
            _ = try await other.save([.complete(try BackendContract.completion("c\(number)"))])
            _ = try await BackendContract.confirmed(by: other)
            // Firestore receives everything in order, so with this answer it has everything that it still listens to.
            _ = try await tasks.document("missing").getDocument(source: .server)
            isOpen = try await tasks.getDocuments(source: .cache).documents.contains { $0.documentID == "c\(number)" }
        }
        #expect(!isOpen)
        // The next one who listens starts from the beginning.
        try await device.goOffline()
        for await case .snapshot(let snapshot) in backend.updates {
            #expect(!snapshot.isCaughtUp)
            break
        }
    }

    /// The user signs out while the backend asks the server. When the answer arrives, it must not connect again.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func catchingUpEndsWhenNobodyListens() async throws {
        let (proxy, device) = (try await Proxy(), try Device())
        device.connect(through: proxy)
        let backend = device.backend(for: user)
        var updates: AsyncStream<FHIRScheduler.BackendUpdate>? = backend.updates
        _ = try await backend.catchUp()
        await proxy.change(to: .hangs)
        // The second call waits for the first one.
        let calls = await backend.startCatchingUp(times: 2)
        while await !proxy.isHoldingData {
            try await _Concurrency.Task.sleep(for: .milliseconds(2))
        }
        // The backend runs this after both calls have begun.
        _ = await backend.startCatchingUp(times: 0)
        withExtendedLifetime(updates) {}
        updates = nil
        await proxy.change(to: .works)
        for call in calls {
            await #expect(throws: FirestoreSchedulerBackend.Disconnected.self) {
                try await call.value
            }
        }
    }

    /// Nobody would notice that the server has refused a change that isn't in the list of unconfirmed calls.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test
    func nothingIsSentIfTheListCannotBeWritten() async throws {
        let device = try Device()
        let backend = device.backend(for: user)
        let changes = [FHIRScheduler.Change.complete(try BackendContract.completion("c"))]
        _ = try await backend.catchUp()
        // There is a file where the directory of the list has to be.
        try Data().write(to: device.directory)
        await #expect(throws: CocoaError.self) {
            try await backend.save(changes)
        }
        try await device.firestore.waitForPendingWrites()
        #expect(try await backend.catchUp().tasks.isEmpty)
        try FileManager.default.removeItem(at: device.directory)
        _ = try await backend.save(changes)
        #expect(BackendContract.summary(try await BackendContract.confirmed(by: backend)) == ["c completed"])
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FirestoreSchedulerBackend {
    /// Starts calls that begin in this order, and before anything that the backend is asked to do later.
    fileprivate func startCatchingUp(times: Int) -> [_Concurrency.Task<FHIRScheduler.Snapshot, any Error>] {
        (0..<times).map { _ in
            _Concurrency.Task { try await catchUp() }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Device {
    /// Has to be called before anything uses Firestore.
    fileprivate func connect(through proxy: Proxy) {
        let settings = firestore.settings
        settings.host = proxy.host
        firestore.settings = settings
    }

    fileprivate func backend(for user: String, timeLimit: Swift.Duration) -> FirestoreSchedulerBackend {
        let document = firestore.document("testUsers/\(user)")
        return FirestoreSchedulerBackend(user: document, subject: "Patient/x", directory: directory, timeLimit: timeLimit)
    }
}
