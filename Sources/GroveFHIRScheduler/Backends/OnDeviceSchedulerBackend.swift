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

    nonisolated public let subject: String

    /// Where the data is kept, or why there is no place for it.
    let persistence: Result<FHIRStore.Persistence, any Error>
    private let subscribers = BackendSubscribers()
    /// Makes sure that one operation has finished before the next one begins.
    private let operationsLock = AsyncSemaphore()
    /// The database, once it has been opened.
    private var store: FHIRStore?
    /// What the database contains, already decoded.
    private var resources = ResourceStore()
    /// The number of the last change that is part of `resources`.
    private var lastChange = 0
    private var generation = 0
    /// The generation of the last snapshot that all open streams got.
    private var sentGeneration = -1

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
            let lastChange = backend.lastChange
            let new: [FHIRStore.Resource]
            do {
                // The rules decide with what is stored now, and not with `resources`, because another process can have changed it.
                new = try await store.update { transaction in
                    let updated = try ResourceStore.result(of: changes) { change in
                        try transaction.resource(change.resourceType, id: change.resourceID).map { try $0.checkedJSON() }
                    }
                    try transaction.save(updated.map { try FHIRStore.Resource(json: $0.canonicalBytes()) })
                    return try transaction.resources(changedAfter: lastChange)
                }
            } catch let refusal as ResourceStore.Refusal {
                new = try await store.resources(changedAfter: lastChange)
                backend.subscribers.send(.refused(changes, reason: refusal.reason))
            }
            // The changes are stored, so nothing may fail from here on.
            await backend.load(new)
            backend.generation += 1
            return backend.sendSnapshot()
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
            backend.sendSnapshot()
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
            let new = try await backend.openStore().resources(changedAfter: backend.lastChange)
            if !new.isEmpty {
                await backend.load(new)
                backend.generation += 1
            }
            guard backend.generation > backend.sentGeneration else {
                return (backend.resources.snapshot(generation: backend.generation), false)
            }
            return (backend.sendSnapshot(), true)
        }
    }

    /// Runs an operation when all earlier ones have finished.
    ///
    /// It doesn't stop if the caller is cancelled. Otherwise, the scheduler would think that the data can't be read or stored.
    private func inOrder<Value: Sendable>(
        _ operation: @escaping @Sendable (isolated OnDeviceSchedulerBackend) async throws -> Value
    ) async throws -> Value {
        try await Task {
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
        self.store = store
        return store
    }

    /// Closes the database and forgets what it contains. The next operation opens it again.
    private func closeStore() throws {
        let store = store
        self.store = nil
        resources = ResourceStore()
        lastChange = 0
        generation += 1
        try store?.close()
    }

    /// Adds what is new in the database.
    private func load(_ new: [FHIRStore.Resource]) async {
        // Decoding takes the most time, so this uses all cores.
        resources.load(await ConcurrentBuild.map(new[...], width: ConcurrentBuild.defaultWidth, ResourceStore.Entry.init))
        lastChange = new.last?.change ?? lastChange
    }

    @discardableResult
    private func sendSnapshot() -> FHIRScheduler.Snapshot {
        let snapshot = resources.snapshot(generation: generation)
        subscribers.send(.snapshot(snapshot))
        sentGeneration = generation
        return snapshot
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRStore.Resource {
    fileprivate var reference: String {
        type + "/" + id
    }

    /// The JSON with its exact numbers, for a resource that changes.
    ///
    /// - Throws: A refusal if somebody else has damaged the resource. It stays as it is then.
    fileprivate func checkedJSON() throws -> LosslessJSONValue {
        guard let json = try? LosslessJSONValue(parsing: json), json["resourceType"]?.text == type, json["id"]?.text == id else {
            throw ResourceStore.Refusal(reason: "\(reference) is damaged.")
        }
        return json
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ResourceStore.Entry {
    fileprivate init(_ resource: FHIRStore.Resource) {
        do {
            self.init(try LosslessJSONValue(parsing: resource.json), storedAs: resource.reference)
        } catch {
            let text = String(decoding: resource.json, as: UTF8.self)
            self.init(undecodable: .string(text), storedAs: resource.reference, reason: "\(resource.reference) isn't JSON: \(error)")
        }
    }
}
