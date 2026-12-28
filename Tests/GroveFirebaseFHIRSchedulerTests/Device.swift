//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FirebaseCore
@preconcurrency import FirebaseFirestore
import Foundation
@testable import GroveFHIRScheduler
@testable import GroveFirebaseFHIRScheduler
import Synchronization
import Testing


/// A device with its own local cache.
@available(iOS 18, macOS 15, watchOS 11, *)
final class Device: Sendable {
    private let name = "device-" + UUID().uuidString
    private let hasPersistentCache: Bool
    private let instance: Mutex<Firestore>
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    var firestore: Firestore {
        instance.withLock { $0 }
    }

    init(hasPersistentCache: Bool = true) throws {
        self.hasPersistentCache = hasPersistentCache
        FirebaseApp.configure(name: name, options: FirestoreEmulator.options())
        instance = Mutex(try Self.makeFirestore(of: name, hasPersistentCache: hasPersistentCache))
    }

    private static func makeFirestore(of name: String, hasPersistentCache: Bool) throws -> Firestore {
        let firestore = Firestore.firestore(app: try #require(FirebaseApp.app(name: name)))
        firestore.settings = settings(for: name, hasPersistentCache: hasPersistentCache)
        return firestore
    }

    private static func settings(for name: String, hasPersistentCache: Bool) -> FirestoreSettings {
        let settings = FirestoreSettings()
        settings.host = FirestoreEmulator.host ?? ""
        settings.isSSLEnabled = false
        settings.cacheSettings = hasPersistentCache ? PersistentCacheSettings() : MemoryCacheSettings()
        settings.dispatchQueue = DispatchQueue(label: name)
        return settings
    }

    func backend(for user: String) -> FirestoreSchedulerBackend {
        FirestoreSchedulerBackend(user: firestore.document("testUsers/\(user)"), subject: "Patient/x", directory: directory)
    }

    /// A backend that uses another database of the same project.
    func backend(for user: String, database: String) throws -> FirestoreSchedulerBackend {
        let firestore = Firestore.firestore(app: try #require(FirebaseApp.app(name: name)), database: database)
        firestore.settings = Self.settings(for: name, hasPersistentCache: hasPersistentCache)
        return FirestoreSchedulerBackend(user: firestore.document("testUsers/\(user)"), subject: "Patient/x", database: database, directory: directory)
    }

    /// The calls that the server hasn't confirmed yet.
    func unconfirmedCalls(of user: String) throws -> [UnconfirmedCalls.Call] {
        let list = try UnconfirmedCalls(user: "\(name)/\(FirestoreEmulator.project)/(default)/testUsers/\(user)", directory: directory)
        return list.all()
    }

    /// Closes Firestore and opens it again with the same cache.
    func restart(online: Bool = true) async throws {
        try await firestore.terminate()
        let restarted = try Self.makeFirestore(of: name, hasPersistentCache: hasPersistentCache)
        instance.withLock { $0 = restarted }
        if !online {
            try await restarted.disableNetwork()
        }
    }

    func goOffline() async throws {
        try await firestore.disableNetwork()
    }

    func goOnline() async throws {
        try await firestore.enableNetwork()
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}
