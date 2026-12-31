//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
import GroveFHIRContract
import GroveFHIRStore
import GroveFoundation
import ModelsR4


/// Keeps the scheduler's data on the device, for apps without a server, and for tests and previews.
///
/// Reinstalling the app or changing the device loses the data. An app that needs to avoid this needs a backend with a server.
///
/// Each user has a database of their own. Don't create two backends for the same user and directory at the same time, and none in a widget or another
/// extension of your app: a backend isn't told what another one stores.
@available(iOS 18, macOS 15, watchOS 11, *)
public actor OnDeviceSchedulerBackend: FHIRScheduler.Backend {
    /// Where the data is kept.
    public enum Persistence: Hashable, Sendable {
        /// In an SQLite database in this directory, or in the app's Application Support directory if it is `nil`.
        case onDisk(directory: URL?)
        /// In memory, as long as the backend exists. This is for tests, previews and simulators.
        case inMemory

        /// In an SQLite database in the app's Application Support directory.
        public static var onDisk: Self {
            .onDisk(directory: nil)
        }
    }

    /// What the database contains at one moment.
    private struct Contents: Sendable {
        let serviceRequests: [ServiceRequest]
        let tasks: [ModelsR4.Task]
        let lastChange: Int

        /// Nothing at all.
        init() {
            (serviceRequests, tasks, lastChange) = ([], [], 0)
        }

        init(_ transaction: FHIRStore.Transaction) throws {
            serviceRequests = try transaction.resources()
            tasks = try transaction.resources()
            lastChange = try transaction.lastChange
        }
    }

    nonisolated public let subject: String

    /// Where the data is kept, or why there is no place for it.
    let persistence: Result<FHIRStore.Persistence, any Error>
    private let subscribers = BackendSubscribers()
    /// Makes sure that one operation has finished before the next one begins.
    private let operationsLock = AsyncSemaphore()
    /// The database, once it has been opened.
    private var store: FHIRStore?
    private var generation = 0
    /// The last change in the snapshot that all open streams got, or `nil` if they need a new one in any case.
    private var sentChange: Int?

    nonisolated public var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
        subscribers.makeStream {
            do {
                let (snapshot, isSent) = try await self.readChanges()
                return isSent ? nil : snapshot
            } catch {
                self.subscribers.send(.disconnected(reason: "The stored tasks can't be read: \(error)"))
                return nil
            }
        }
    }

    /// Creates a backend.
    ///
    /// - Parameters:
    ///   - subject: The reference to the user. An app without accounts uses the default.
    ///   - persistence: Where the data is kept.
    public init(subject: String = "Patient/local", persistence: Persistence = .onDisk) {
        self.subject = subject
        self.persistence = Result {
            switch persistence {
            case .inMemory:
                return .inMemory
            case .onDisk(let directory):
                // Apps have data under these names, so they can't be changed any more.
                let directory = try directory ?? StorageNamespace.app.directory(StorageNamespace.Component("FHIRTasks"))
                // As a hash, because the reference can contain characters that aren't allowed in a file name.
                return .file(directory.appendingPathComponent(DerivedID.make(from: [subject]), isDirectory: false).appendingPathExtension("sqlite"))
            }
        }
    }

    public func save(_ changes: [FHIRScheduler.Change]) async throws -> FHIRScheduler.Snapshot {
        try await inOrder { backend in
            let store = try backend.openStore()
            let contents: Contents
            do {
                contents = try await store.update { transaction in
                    let updated = try ResourceStore.result(of: changes) { try transaction.json(of: $0) }
                    for json in updated {
                        try transaction.save(json)
                    }
                    // This is part of the same step, because an error after it would look as if nothing was stored.
                    return try Contents(transaction)
                }
            } catch let refusal as ResourceStore.Refusal {
                contents = try await store.read { try Contents($0) }
                backend.subscribers.send(.refused(changes, reason: refusal.reason))
            }
            return backend.sendSnapshot(of: contents)
        }
    }

    public func catchUp() async throws -> FHIRScheduler.Snapshot {
        try await readChanges().snapshot
    }

    /// Deletes all data of the user from the device.
    public func deleteAllData() async throws {
        try await inOrder { backend in
            try backend.closeStore()
            if case .file(let file) = try backend.persistence.get() {
                try FHIRStore.delete(file)
            }
            backend.sendSnapshot(of: Contents())
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension OnDeviceSchedulerBackend {
    /// Reads what is new in the database, and tells all open streams about it.
    ///
    /// - Returns: A snapshot, and whether the open streams just got it. They didn't if they know it already.
    private func readChanges() async throws -> (snapshot: FHIRScheduler.Snapshot, isSent: Bool) {
        try await inOrder { backend in
            let contents = try await backend.openStore().read { try Contents($0) }
            guard contents.lastChange != backend.sentChange else {
                return (backend.snapshot(of: contents), false)
            }
            return (backend.sendSnapshot(of: contents), true)
        }
    }

    /// Runs an operation when all earlier ones have finished.
    ///
    /// It doesn't stop if the caller is cancelled. Otherwise, the scheduler would think that the data can't be read or stored.
    private func inOrder<Value: Sendable>(
        _ operation: @escaping @Sendable (isolated OnDeviceSchedulerBackend) async throws -> Value
    ) async throws -> Value {
        try await _Concurrency.Task {
            await operationsLock.wait()
            defer {
                operationsLock.signal()
            }
            do {
                return try await operation(self)
            } catch {
                // Some errors would stay as long as the file is open, for example if it could only be read when it was opened.
                if case .file = try? persistence.get() {
                    try? closeStore()
                }
                throw error
            }
        }.value
    }

    /// The database, which is opened if it isn't open yet.
    ///
    /// A database that can't be read is an error and never treated as empty. Otherwise, the user's data would be overwritten.
    private func openStore() throws -> FHIRStore {
        if let store {
            if store.isInPlace {
                return store
            }
            // The app has deleted the file without telling this backend. What is saved from now on needs a new one.
            try closeStore()
        }
        let store = try FHIRStore(persistence.get())
        // Every snapshot contains all of them.
        store.cacheInMemory(ServiceRequest.self)
        store.cacheInMemory(ModelsR4.Task.self)
        self.store = store
        return store
    }

    /// Closes the database. The next operation opens it again.
    private func closeStore() throws {
        let store = store
        self.store = nil
        sentChange = nil
        try store?.close()
    }

    private func snapshot(of contents: Contents) -> FHIRScheduler.Snapshot {
        FHIRScheduler.Snapshot(generation: generation, serviceRequests: contents.serviceRequests, tasks: contents.tasks)
    }

    /// Tells all open streams what is stored.
    @discardableResult
    private func sendSnapshot(of contents: Contents) -> FHIRScheduler.Snapshot {
        generation += 1
        sentChange = contents.lastChange
        let snapshot = snapshot(of: contents)
        subscribers.send(.snapshot(snapshot))
        return snapshot
    }
}


/// The rules for changes work with JSON, because other backends also have to keep what FHIRModels doesn't know.
@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRStore.Transaction {
    /// The resource that a change is about, or `nil` if there is none.
    fileprivate func json(of change: FHIRScheduler.Change) throws -> LosslessJSONValue? {
        switch change {
        case .create, .end, .void:
            try resource(ServiceRequest.self, id: change.resourceID).map { try LosslessJSONValue(encoding: $0) }
        case .complete, .skip, .undo:
            try resource(ModelsR4.Task.self, id: change.resourceID).map { try LosslessJSONValue(encoding: $0) }
        }
    }

    fileprivate func save(_ json: LosslessJSONValue) throws {
        if json["resourceType"]?.text == ModelsR4.Task.resourceType.rawValue {
            try save([JSONDecoder().decode(ModelsR4.Task.self, from: json.canonicalBytes())])
        } else {
            try save([JSONDecoder().decode(ServiceRequest.self, from: json.canonicalBytes())])
        }
    }
}
