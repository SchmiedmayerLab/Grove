//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import SQLite3
import SwiftData


/// Carries the titles and instructions of tasks over from stores that kept them in a format SwiftData can no longer read.
///
/// Opening such a store with the current model drops the columns of the previous format.
/// The migration therefore reads them before the store is opened, and is applied right after.
@available(iOS 18, macOS 15, watchOS 11, *)
struct IOS26StringLocalizationValuesMigration {
    private struct MigrationError: Error {
        // periphery:ignore - surfaced through the reflection-based description of the thrown error
        let message: String
    }

    /// A row of the table that SwiftData stores the tasks in.
    private struct TaskRow {
        let primaryKey: Int64
        let taskId: String
        let previousVersion: Int64?
        let nextVersion: Int64?
        let title: String.LocalizationValue
        let instructions: String.LocalizationValue
    }

    /// All versions of every task, from the first to the latest one.
    private let versionsByTaskId: [String: [TaskRow]]

    init(databaseUrl url: URL) throws {
        versionsByTaskId = try Dictionary(grouping: Self.readTasks(from: url), by: \.taskId).mapValues(Self.sortedByVersion)
    }

    /// Reads all tasks, or none if the store doesn't use the previous format.
    private static func readTasks(from url: URL) throws -> [TaskRow] {
        var database: OpaquePointer?
        var statement: OpaquePointer?
        defer {
            // Both functions accept `nil`. The connection exists even if opening the database failed, and it only closes after its statement.
            sqlite3_finalize(statement)
            sqlite3_close(database)
        }

        func databaseError() -> MigrationError {
            MigrationError(message: String(cString: sqlite3_errmsg(database)))
        }
        func nextRow() throws -> Bool {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: true
            case SQLITE_DONE: false
            default: throw databaseError()
            }
        }
        func integer(at column: Int32) -> Int64? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
        }
        func string(at column: Int32) throws -> String {
            guard let text = sqlite3_column_text(statement, column) else {
                throw MigrationError(message: "Unexpected NULL in column \(String(cString: sqlite3_column_name(statement, column)))")
            }
            return String(cString: text)
        }

        let query = "SELECT Z_PK, ZID, ZPREVIOUSVERSION, ZNEXTVERSION, ZKEY1, ZARGUMENTS1, ZKEY, ZARGUMENTS FROM ZTASK"
        guard sqlite3_open_v2(url.path(percentEncoded: false), &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw databaseError()
        }
        // SQLite reports a missing table or column as `SQLITE_ERROR`, and an unreadable file with other codes.
        guard sqlite3_table_column_metadata(database, nil, "ZTASK", "ZKEY", nil, nil, nil, nil, nil) != SQLITE_ERROR else {
            return []
        }
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else {
            throw databaseError()
        }
        var tasks: [TaskRow] = []
        while try nextRow() {
            tasks.append(TaskRow(
                primaryKey: sqlite3_column_int64(statement, 0),
                taskId: try string(at: 1),
                previousVersion: integer(at: 2),
                nextVersion: integer(at: 3),
                title: try .construct(fromKey: string(at: 4), arguments: string(at: 5)),
                instructions: try .construct(fromKey: string(at: 6), arguments: string(at: 7))
            ))
        }
        return tasks
    }

    /// Orders the versions of a single task from the first to the latest one.
    private static func sortedByVersion(_ versions: [TaskRow]) throws -> [TaskRow] {
        let firstVersions = versions.filter { $0.previousVersion == nil }
        guard let firstVersion = firstVersions.first, firstVersions.count == 1 else {
            throw MigrationError(message: "Unable to find first task version")
        }
        var remaining = Dictionary(uniqueKeysWithValues: versions.map { ($0.primaryKey, $0) })
        remaining[firstVersion.primaryKey] = nil
        var sorted = [firstVersion]
        while let nextVersion = sorted.last?.nextVersion {
            guard let next = remaining.removeValue(forKey: nextVersion) else {
                throw MigrationError(message: "Unable to find next task version")
            }
            sorted.append(next)
        }
        guard remaining.isEmpty else {
            throw MigrationError(message: "Found task versions that are not linked to the first version")
        }
        return sorted
    }

    func apply(to context: ModelContext) throws {
        for (taskId, versions) in versionsByTaskId {
            let tasks = try context.fetch(FetchDescriptor<Task>(predicate: #Predicate { $0.id == taskId }))
            let storedVersions = tasks.first.map { Array($0.allVersions) } ?? []
            guard storedVersions.count == versions.count else {
                throw MigrationError(message: "The versions of a task changed while opening the store")
            }
            for (task, version) in zip(storedVersions, versions) {
                task._updateTitle(version.title, instructions: version.instructions)
            }
        }
        try context.save()
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension String.LocalizationValue {
    /// Constructs a `String.LocalizationValue` from its SwiftData SQLite representation (i.e., a `key` String and a JSON-encoded `arguments` Blob)
    fileprivate static func construct(fromKey key: String, arguments: String) throws -> String.LocalizationValue {
        // The key is plain text and can contain quotes or line breaks, while the arguments are already JSON-encoded.
        let encodedKey = String(decoding: try JSONEncoder().encode(key), as: UTF8.self)
        let json = #"{"key": \#(encodedKey), "arguments": \#(arguments)}"#
        return try JSONDecoder().decode(String.LocalizationValue.self, from: Data(json.utf8))
    }
}
#endif
