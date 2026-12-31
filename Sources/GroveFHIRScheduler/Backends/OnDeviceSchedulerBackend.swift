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
    private typealias Resources = FHIRStore.ResourcesInMemory<ResourceStore.Entry>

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
    /// The database and what it contains, once it has been opened.
    private var resources: Resources?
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
            let resources = try backend.openResources()
            let stored: Resources.Contents
            do {
                stored = try await resources.update { transaction in
                    // The rules decide with what is in the database, and not with what is in memory, because another process can have changed it.
                    let updated = try ResourceStore.result(of: changes) { change in
                        try transaction.resource(change.resourceType, id: change.resourceID).map { try $0.checkedJSON() }
                    }
                    try transaction.save(updated.map { try FHIRStore.Resource(json: $0.canonicalBytes()) })
                }
            } catch let refusal as ResourceStore.Refusal {
                stored = try await resources.all()
                backend.subscribers.send(.refused(changes, reason: refusal.reason))
            }
            return backend.sendSnapshot(of: stored.values, lastChange: stored.lastChange)
        }
    }

    public func catchUp() async throws -> FHIRScheduler.Snapshot {
        try await readChanges().snapshot
    }

    /// Deletes all data of the user from the device.
    public func deleteAllData() async throws {
        try await inOrder { backend in
            try backend.closeResources()
            if case .file(let file) = try backend.persistence.get() {
                try FHIRStore.delete(file)
            }
            backend.sendSnapshot(of: [], lastChange: 0)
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
            let stored = try await backend.openResources().all()
            guard stored.lastChange != backend.sentChange else {
                return (FHIRScheduler.Snapshot(generation: backend.generation, entries: stored.values), false)
            }
            return (backend.sendSnapshot(of: stored.values, lastChange: stored.lastChange), true)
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
                    try? closeResources()
                }
                throw error
            }
        }.value
    }

    /// The database, which is opened if it isn't open yet.
    ///
    /// A database that can't be read is an error and never treated as empty. Otherwise, the user's data would be overwritten.
    private func openResources() throws -> Resources {
        if let resources {
            if resources.store.isInPlace {
                return resources
            }
            // The app has deleted the file without telling this backend. What is saved from now on needs a new one.
            try closeResources()
        }
        let resources = try FHIRStore(persistence.get()).keepInMemory(["ServiceRequest", "Task"]) { new in
            // Decoding takes the most time, so this uses all cores.
            await ConcurrentBuild.map(new[...], width: ConcurrentBuild.defaultWidth, ResourceStore.Entry.init)
        }
        self.resources = resources
        return resources
    }

    /// Closes the database and forgets what it contains. The next operation opens it again.
    private func closeResources() throws {
        let store = resources?.store
        resources = nil
        sentChange = nil
        try store?.close()
    }

    /// Tells all open streams what is stored.
    @discardableResult
    private func sendSnapshot(of entries: [ResourceStore.Entry], lastChange: Int) -> FHIRScheduler.Snapshot {
        generation += 1
        sentChange = lastChange
        let snapshot = FHIRScheduler.Snapshot(generation: generation, entries: entries)
        subscribers.send(.snapshot(snapshot))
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
