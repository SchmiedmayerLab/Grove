//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
public import Foundation
import GroveFHIRContract
import GroveFoundation


/// Keeps the scheduler's data in a file on the device, for apps without a server.
///
/// Reinstalling the app or changing the device loses the data. An app that needs to avoid this needs a backend with a server.
///
/// Each user has a file of their own. Don't create two backends for the same user and directory at the same time.
@available(iOS 18, macOS 15, watchOS 11, *)
public actor OnDeviceSchedulerBackend: SchedulerBackend {
    nonisolated public let subject: String

    private let directory: Result<URL, any Error>
    private let subscribers = BackendSubscribers()
    private var number = 0
    /// The contents of the file, or `nil` as long as it couldn't be read.
    private var log: ResourceLog?

    private var file: URL {
        get throws {
            // The reference can contain characters that aren't allowed in a file name.
            let name = SHA256.hash(data: Data(subject.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
            return try directory.get().appendingPathComponent(name, isDirectory: false).appendingPathExtension("ndjson")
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

    nonisolated public func updates() -> AsyncStream<SchedulerBackendUpdate> {
        subscribers.makeStream {
            do {
                return try await self.catchUp()
            } catch {
                self.subscribers.send(.problem(.disconnected(reason: "The stored tasks can't be read: \(error)")))
                return nil
            }
        }
    }

    public func save(_ changes: [SchedulerChange]) throws -> SchedulerSnapshot {
        var log = try openLog()
        do {
            try log.append(changes)
            self.log = log
        } catch let refusal as ResourceStore.Refusal {
            subscribers.send(.problem(.refused(changes, reason: refusal.reason)))
        }
        number += 1
        let snapshot = log.store.snapshot(number: number)
        subscribers.send(.snapshot(snapshot))
        return snapshot
    }

    public func catchUp() throws -> SchedulerSnapshot {
        try openLog().store.snapshot(number: number)
    }

    /// Deletes all data of the user from the device.
    public func deleteAllData() throws {
        let file = try file
        if FileManager.default.itemExists(at: file) {
            try FileManager.default.removeItem(at: file)
        }
        log = nil
        number += 1
        subscribers.send(.snapshot(try catchUp()))
    }

    private func openLog() throws -> ResourceLog {
        if let log {
            return log
        }
        // An unreadable file is an error and never treated as empty. Otherwise, the user's data would be overwritten.
        let log = try ResourceLog(file: file)
        self.log = log
        return log
    }
}
