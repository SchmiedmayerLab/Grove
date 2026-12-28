//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
import GroveFHIRContract
import GroveFoundation


/// Keeps the scheduler's data in a file on the device, for apps without a server.
///
/// Reinstalling the app or changing the device loses the data. An app that needs to avoid this needs a backend with a server.
///
/// Each user has a file of their own. Don't create two backends for the same user and directory at the same time, and none in a widget or another extension of
/// your app. Otherwise, changes get lost.
@available(iOS 18, macOS 15, watchOS 11, *)
public actor OnDiskSchedulerBackend: FHIRScheduler.Backend {
    nonisolated public let subject: String

    private let directory: Result<URL, any Error>
    private let subscribers = BackendSubscribers()
    private var generation = 0
    /// The contents of the file, or `nil` as long as it hasn't been read.
    private var log: ResourceLog?
    private var loading: Task<ResourceLog, any Error>?

    private var file: URL {
        get throws {
            // The reference can contain characters that aren't allowed in a file name.
            try directory.get().appendingPathComponent(DerivedID.make(from: [subject]), isDirectory: false).appendingPathExtension("ndjson")
        }
    }

    nonisolated public var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
        subscribers.makeStream {
            do {
                return try await self.catchUp()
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
    ///   - directory: The directory for the files. By default, it is in the app's Application Support directory.
    public init(subject: String = "Patient/local", directory: URL? = nil) {
        self.subject = subject
        self.directory = Result {
            try directory ?? StorageNamespace.app.directory(StorageNamespace.Component("FHIRTasks"))
        }
    }

    public func save(_ changes: [FHIRScheduler.Change]) async throws -> FHIRScheduler.Snapshot {
        // From here on, nothing may be awaited until the changes are stored. Otherwise, another call could change the file in between.
        _ = try await openLog()
        do {
            try log?.append(changes)
        } catch let refusal as ResourceStore.Refusal {
            subscribers.send(.refused(changes, reason: refusal.reason))
        }
        generation += 1
        let snapshot = try await catchUp()
        subscribers.send(.snapshot(snapshot))
        return snapshot
    }

    public func catchUp() async throws -> FHIRScheduler.Snapshot {
        try await openLog().store.snapshot(generation: generation)
    }

    /// Deletes all data of the user from the device.
    public func deleteAllData() async throws {
        let file = try file
        loading = nil
        if FileManager.default.itemExists(at: file) {
            try FileManager.default.removeItem(at: file)
        }
        log = nil
        generation += 1
        subscribers.send(.snapshot(try await catchUp()))
    }

    /// The contents of the file, which is read the first time.
    ///
    /// An unreadable file is an error and never treated as empty. Otherwise, the user's data would be overwritten.
    private func openLog() async throws -> ResourceLog {
        while true {
            if let log {
                return log
            }
            let file = try file
            let loading = loading ?? Task { try await ResourceLog(file: file) }
            self.loading = loading
            let result = await loading.result
            // Another call can have done this already, or deleted the file.
            if self.loading == loading {
                self.loading = nil
                log = try result.get()
            }
        }
    }
}
