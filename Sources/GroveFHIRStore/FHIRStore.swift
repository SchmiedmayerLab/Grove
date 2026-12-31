//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
import GRDB


/// Keeps FHIR resources in an SQLite database, in a file or in memory.
///
/// Every resource is stored as the JSON that it was given, and comes back exactly like that, including everything that isn't known here. The store
/// has no rules for which resources can change: whoever uses it checks them in ``update(_:)``.
///
/// Several stores can use the same file, also in different processes. No change gets lost then, but a store isn't told about the changes of
/// another one. ``resources(changedAfter:types:)`` finds them.
///
/// If all resources of a type are needed often, ``keepInMemory(_:decodedBy:)`` avoids reading and decoding them every time.
package final class FHIRStore: Sendable {
    /// Where a store keeps the resources.
    package enum Persistence: Hashable, Sendable {
        /// In this file. While something is stored, there is a second file next to it, whose name ends with `-journal`.
        case file(URL)
        /// In memory, until the store is deallocated.
        case inMemory
    }

    /// The file was made by a newer version of this module, which can have stored something that this version doesn't understand.
    package struct NewerFormat: Error, CustomStringConvertible {
        package var description: String {
            "The database was created by a newer version of the app."
        }
    }

    /// The version of the table that this module creates. SQLite keeps it in the file.
    private static let format = 1

    private let queue: DatabaseQueue
    /// The file that was opened and its number in the file system, or `nil` if the resources are in memory.
    private let file: (url: URL, number: [String])?

    /// Whether the file is still where it was when the store was opened.
    ///
    /// If somebody has deleted or moved it, this store can't save anything any more.
    package var isInPlace: Bool {
        file.map { Self.number(of: $0.url) == $0.number } ?? true
    }

    /// Opens a store, and creates the file if there is none.
    ///
    /// - Throws: An error if the file can't be opened, isn't a database, or was made by a newer version of the app. What the file contains stays as it is
    ///     then.
    package init(_ persistence: Persistence) throws {
        var configuration = Configuration()
        // Another process can be in the middle of an update.
        configuration.busyMode = .timeout(5)
        switch persistence {
        case .inMemory:
            queue = try DatabaseQueue(configuration: configuration)
            file = nil
        case .file(let url):
            // The database keeps SQLite's normal journal. The other mode, WAL, can't be turned on while another process opens the same file.
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            queue = try DatabaseQueue(path: url.path, configuration: configuration)
            // An update is complete when SQLite has deleted the journal. With `EXTRA`, it also waits until that is on the disk. Otherwise, the last
            // update can be undone if the device loses power.
            try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA synchronous = EXTRA") }
            file = (url, Self.number(of: url))
        }
        try queue.write(Self.createTable)
    }

    /// Creates the table if there is none.
    ///
    /// Apps have files with this table, so it can't be changed any more. A new format has to change the table of the earlier one here.
    private static func createTable(in database: Database) throws {
        // This is one transaction, so nobody else can see the file without its table, or create it too.
        guard try checkedFormat(of: database) == 0 else {
            return
        }
        // Storing a resource gives it a new `change`, which is larger than all earlier ones. The table must not become `WITHOUT ROWID`, because SQLite
        // doesn't report changes to such a table, so nobody could observe it.
        try database.execute(sql: """
            CREATE TABLE resource (
                change INTEGER PRIMARY KEY AUTOINCREMENT,
                type TEXT NOT NULL,
                id TEXT NOT NULL,
                json TEXT NOT NULL,
                UNIQUE (type, id)
            );
            PRAGMA user_version = \(format);
            """)
    }

    /// The version of the table in the file, or 0 if there is no table yet.
    ///
    /// - Throws: ``NewerFormat`` if this module doesn't know the version. Another process can have changed the file since it was opened.
    @discardableResult
    private static func checkedFormat(of database: Database) throws -> Int {
        let found = try Int.fetchOne(database, sql: "PRAGMA user_version") ?? 0
        guard (0...format).contains(found) else {
            throw NewerFormat()
        }
        return found
    }

    /// Deletes the file of a store and everything that belongs to it. No store may use it at that time.
    package static func delete(_ file: URL) throws {
        // The file itself goes first. SQLite ignores the journal if this is interrupted.
        for suffix in ["", "-journal"] {
            do {
                try FileManager.default.removeItem(at: file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + suffix))
            } catch CocoaError.fileNoSuchFile {
                continue
            }
        }
    }

    /// What the file system uses to tell a file from another one that has the same name later. It is empty if there is no file.
    private static func number(of file: URL) -> [String] {
        let attributes = (try? FileManager.default.attributesOfItem(atPath: file.path)) ?? [:]
        // As text, because these numbers can be too large for an `Int` on a watch.
        return [.systemNumber, .systemFileNumber].compactMap { attributes[$0].map(String.init(describing:)) }
    }

    /// The resources that were stored after a change, in the order in which they were stored.
    ///
    /// - Parameters:
    ///   - change: The ``Resource/change`` of the last resource that is known already, or 0 for all resources.
    ///   - types: The types of the resources, or nothing for all types.
    package func resources(changedAfter change: Int, types: Set<String> = []) async throws -> [Resource] {
        try await queue.read { database in
            try Self.checkedFormat(of: database)
            return try Transaction(database: database).resources(changedAfter: change, types: types)
        }
    }

    /// Reads and stores resources in one step.
    ///
    /// Nobody else can change something in the meantime, also not in another process.
    ///
    /// - Parameter body: Reads what it needs to know, and stores resources. If it throws an error, nothing is stored.
    /// - Throws: The error of `body`, a `CancellationError`, or another error if the resources can't be stored. Nothing is stored in all of these cases.
    package func update<Result: Sendable>(_ body: @Sendable (Transaction) throws -> Result) async throws -> Result {
        try await queue.write { database in
            try Self.checkedFormat(of: database)
            return try body(Transaction(database: database))
        }
    }

    /// Closes the store when everything that is running has finished.
    ///
    /// Don't use it any more afterwards. SQLite reports this as an error on Apple platforms, but crashes on Linux.
    package func close() throws {
        try queue.close()
    }
}
