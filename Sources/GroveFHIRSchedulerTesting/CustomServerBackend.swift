//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


package import Foundation
import GroveFHIRContract
package import GroveFHIRScheduler
import GroveFoundation
import Synchronization


/// Stores the scheduler's resources on a custom server, and works offline.
///
/// This is a proof of concept, and only used by tests. It shows that the scheduler works with any server that can answer the two requests of
/// ``CustomServerBackend/Server``, and can become a real module when an app needs it. Before that, everything that it keeps on the device should move
/// into a database: the whole copy is written after every change, and a call whose file is damaged is skipped without a report.
///
/// The backend keeps a copy of what the server has, and a list of the calls that the server hasn't confirmed yet. What the scheduler sees is the copy with
/// these calls on top. There is never more than one request at a time.
///
/// It sends requests by itself as long as somebody reads the ``updates``.
@available(iOS 18, macOS 15, watchOS 11, *)
package actor CustomServerBackend: FHIRScheduler.Backend {
    /// A call that the server hasn't confirmed yet.
    private struct UnsentCall {
        let call: UnconfirmedCalls.Call
        /// What the scheduler has passed. After a restart, it is found out from the resources.
        let changes: [FHIRScheduler.Change]
    }

    /// What the device has got from the server.
    private struct Copy {
        var resources = ResourceStore()
        /// Marks how much the device has got, or `nil` if it has nothing.
        var cursor: String?
    }

    /// The streams that somebody reads. A connection lasts as long as there is at least one.
    private struct Streams {
        var number = 0
        /// The number of the current or last connection.
        var connection = 0
    }

    /// The server has refused a call, but nobody would hear about it.
    private struct NobodyListens: Error {}

    nonisolated package let subject: String

    private let server: any Server
    private let directory: URL?
    private let isAutomatic: Bool
    private let retryDelay: @Sendable (_ numberOfFailures: Int) -> Duration
    private let subscribers = BackendSubscribers()
    /// This isn't a part of the actor's state, because a stream can be closed and another one opened before the actor hears about it.
    nonisolated private let streams = Mutex(Streams())
    /// Held during a request, so that nothing else changes the copy meanwhile.
    private let requestLock = AsyncSemaphore()

    private var copy = Copy()
    private var unconfirmedCalls: UnconfirmedCalls?
    private var unsent: [UnsentCall] = []
    private var isLoaded = false
    /// Whether there is something to show: the data from an earlier start, a saved change, or the first answer or failure of the server.
    private var hasData = false
    /// Whether the last request has failed. The scheduler gets a snapshot when the connection is back, also if nothing has changed.
    private var hasLostConnection = false
    private var generation = 0
    /// The connection in which the device has got everything that the server had.
    private var caughtUpConnection: Int?
    private var isStopped = false
    private var synchronization: (id: UUID, task: Task<Void, Never>)?

    /// The file with the copy.
    private var file: URL? {
        directory?.appendingPathComponent("copy.json", isDirectory: false)
    }

    /// What the server has, and what it will have once it has got all calls.
    private var resources: ResourceStore {
        unsent.reduce(into: copy.resources) { $0.load($1.call) }
    }

    private var isOpen: Bool {
        streams.withLock { $0.number > 0 }
    }

    /// Whether the device has got everything that the server had when the current connection began.
    private var isCaughtUp: Bool {
        caughtUpConnection == streams.withLock { $0.connection }
    }

    nonisolated package var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
        streams.withLock { streams in
            streams.connection += streams.number == 0 ? 1 : 0
            streams.number += 1
        }
        return subscribers.makeStream {
            await self.open()
        } onClose: { [weak self] in
            guard let self else {
                return
            }
            streams.withLock { $0.number -= 1 }
            Task {
                await self.closeIfUnused()
            }
        }
    }

    /// - Parameters:
    ///   - subject: The reference to the user.
    ///   - server: Sends the requests for this user.
    ///   - directory: Where the data of this user is kept on the device, or `nil` to keep it in memory. No other backend may use it.
    ///   - isAutomatic: Whether the backend exchanges everything with the server by itself. Otherwise, it waits for ``exchange()`` and ``catchUp()``.
    ///   - retryDelay: How long to wait after the server couldn't be reached.
    package init(
        subject: String,
        server: any Server,
        directory: URL?,
        isAutomatic: Bool = true,
        retryDelay: @escaping @Sendable (_ numberOfFailures: Int) -> Duration = CustomServerBackend.delay
    ) {
        self.subject = subject
        self.server = server
        self.directory = directory
        self.isAutomatic = isAutomatic
        self.retryDelay = retryDelay
    }

    /// Twice as long after every failure, but not longer than five minutes.
    package static func delay(after numberOfFailures: Int) -> Duration {
        .seconds(min(1 << min(numberOfFailures, 9), 300))
    }

    @discardableResult
    package func save(_ changes: [FHIRScheduler.Change]) throws -> FHIRScheduler.Snapshot {
        try load()
        let new: [ResourceStore.Entry]
        do {
            new = try resources.result(of: changes)
        } catch let refusal as ResourceStore.Refusal {
            subscribers.send(.refused(changes, reason: refusal.reason))
            return publish()
        }
        let call = try unconfirmedCalls?.add(new) ?? UnconfirmedCalls.Call(resources: new)
        unsent.append(UnsentCall(call: call, changes: changes))
        let snapshot = publish()
        synchronize()
        return snapshot
    }

    package func catchUp() async throws -> FHIRScheduler.Snapshot {
        // It doesn't stop if the caller is cancelled. Otherwise, the scheduler would think that the server can't be reached.
        try await Task {
            defer {
                synchronize()
            }
            return try await oneAtATime { backend in
                try await backend.fetch()
                return backend.publish()
            }
        }.value
    }
}


// MARK: Requests

@available(iOS 18, macOS 15, watchOS 11, *)
extension CustomServerBackend {
    /// Runs requests when all earlier ones have finished.
    private func oneAtATime<Result: Sendable>(_ requests: (isolated CustomServerBackend) async throws -> Result) async throws -> Result {
        await requestLock.wait()
        defer {
            requestLock.signal()
        }
        if try load() {
            // The server may not be there, but the copy is.
            publish()
        }
        do {
            let result = try await requests(self)
            hasLostConnection = false
            return result
        } catch {
            hasLostConnection = true
            if !hasData {
                // The scheduler has to know that there is nothing to show yet.
                publish()
            }
            throw error
        }
    }

    /// Gets everything that is new on the server.
    private func fetch() async throws {
        let connection = streams.withLock { $0.connection }
        var new = copy
        var hasMore = true
        while hasMore {
            do {
                let page = try await server.changes(after: new.cursor)
                for json in page.resources {
                    new.resources.load(json)
                }
                new.cursor = page.cursor
                hasMore = page.hasMore
            } catch Failure.unknownCursor where new.cursor != nil {
                new = Copy()
            }
        }
        // The scheduler only sees the pages together. Otherwise, a task could be missing whose old version is on one page and the new one on the next.
        try store(new)
        // If a new connection has begun in the meantime, this answer can be too old for it.
        caughtUpConnection = connection
    }

    /// Sends the oldest call.
    private func send(_ next: UnsentCall) async throws {
        do {
            try await server.store(next.call.resources.map { Write(resource: $0.json, expectedStatuses: $0.statusesBefore) })
            var new = copy
            new.resources.load(next.call)
            try store(new)
        } catch Failure.refused(let reason) {
            // The scheduler has to know what is stored instead when it learns about the refusal. It also finds out then if an earlier try has worked, whose
            // answer got lost, and someone has changed the resource since.
            try await fetch()
            guard subscribers.send(.refused(next.changes, reason: reason)) else {
                throw NobodyListens()
            }
        }
        // From here on, the call isn't sent again after a restart. If the app ends before, the server recognizes that it has the resources already.
        unconfirmedCalls?.remove(next.call.id)
        unsent.removeAll { $0.call.id == next.call.id }
        publish()
    }

    /// Gets what is new, if that isn't known, and sends all calls.
    package func exchange() async throws {
        try await oneAtATime { backend in
            if !backend.isCaughtUp || backend.hasLostConnection {
                try await backend.fetch()
                backend.publish()
            }
            while let next = backend.unsent.first {
                try Task.checkCancellation()
                try await backend.send(next)
            }
        }
    }

    /// Exchanges everything with the server in the background, and tries again until that has worked.
    private func synchronize() {
        guard isAutomatic, isOpen, !isStopped, synchronization == nil else {
            return
        }
        let id = UUID()
        let task = Task {
            var numberOfFailures = 0
            while !Task.isCancelled, !isCaughtUp || hasLostConnection || !unsent.isEmpty {
                do {
                    try await exchange()
                } catch Failure.notAllowed(let reason) {
                    // Trying again doesn't help. The next call from the scheduler does it.
                    subscribers.send(.disconnected(reason: reason))
                    break
                } catch {
                    numberOfFailures += 1
                    try? await Task.sleep(for: retryDelay(numberOfFailures))
                }
            }
            if synchronization?.id == id {
                synchronization = nil
            }
        }
        synchronization = (id, task)
    }
}


// MARK: Data on the device

@available(iOS 18, macOS 15, watchOS 11, *)
extension CustomServerBackend {
    private func open() -> FHIRScheduler.Snapshot? {
        do {
            try load()
        } catch {
            subscribers.send(.disconnected(reason: "The stored tasks can't be read: \(error)"))
            return nil
        }
        synchronize()
        // The last snapshot can say that the connection before this one was caught up, so this is a new one.
        generation += 1
        return hasData ? snapshot(isCaughtUp: isCaughtUp) : nil
    }

    private func closeIfUnused() {
        if !isOpen {
            synchronization?.task.cancel()
            synchronization = nil
        }
    }

    /// Stops the backend as if the app was killed. It doesn't change anything on the device any more, so that a test can create the next one.
    package func stop() {
        isStopped = true
        synchronization?.task.cancel()
        synchronization = nil
    }

    /// Reads what is there from an earlier start of the app.
    ///
    /// - Returns: Whether there is something to show that nobody has seen yet.
    @discardableResult
    private func load() throws -> Bool {
        guard !isLoaded else {
            return false
        }
        if let file, FileManager.default.fileExists(atPath: file.path) {
            let json = try LosslessJSONValue(parsing: Data(contentsOf: file))
            copy.cursor = json["cursor"]?.text
            for resource in json["resources"]?.elements ?? [] {
                copy.resources.load(resource)
            }
            hasData = true
        }
        unconfirmedCalls = try directory.map { try UnconfirmedCalls(user: subject, directory: $0) }
        unsent = (unconfirmedCalls?.all() ?? []).map { UnsentCall(call: $0, changes: $0.changes) }
        hasData = hasData || !unsent.isEmpty
        isLoaded = true
        return hasData
    }

    /// Replaces the copy, on the device first.
    private func store(_ new: Copy) throws {
        guard !isStopped else {
            throw CancellationError()
        }
        if let file {
            let json: LosslessJSONValue = .object([
                "cursor": new.cursor.map { .string($0) } ?? .null,
                "resources": .array(new.resources.allResources)
            ])
            try FileManager.default.prepareForWriting(to: file)
            try json.canonicalBytes().write(to: file, options: .atomic)
        }
        copy = new
    }

    private func snapshot(isCaughtUp: Bool) -> FHIRScheduler.Snapshot {
        resources.snapshot(generation: generation, isCaughtUp: isCaughtUp, unconfirmed: unsent.reduce(into: []) { $0.formUnion($1.call.references) })
    }

    @discardableResult
    private func publish() -> FHIRScheduler.Snapshot {
        generation += 1
        hasData = true
        // No connection can begin in the meantime. Otherwise, its stream could get a snapshot that says that the last connection was caught up.
        return streams.withLock { streams in
            let snapshot = snapshot(isCaughtUp: caughtUpConnection == streams.connection)
            subscribers.send(.snapshot(snapshot))
            return snapshot
        }
    }
}
