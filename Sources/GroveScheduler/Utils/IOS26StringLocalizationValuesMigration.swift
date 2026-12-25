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


@available(iOS 18, macOS 15, watchOS 11, *)
struct IOS26StringLocalizationValuesMigration: ~Copyable {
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
    
    fileprivate struct Entry {
        let taskId: String
        /// The task's version, modeled as the index of this particular version of the task, in the ordered list of all its versions.
        let taskVersion: Int
        let title: String.LocalizationValue
        let instructions: String.LocalizationValue
    }
    
    private let entries: [Entry]
    
    init(databaseUrl url: URL) throws {
        entries = try Dictionary(grouping: Self.readTasks(from: url), by: \.taskId).values.flatMap { versions in
            try Self.sortedByVersion(versions).enumerated().map { index, task in
                Entry(taskId: task.taskId, taskVersion: index, title: task.title, instructions: task.instructions)
            }
        }
    }

    private static func readTasks(from url: URL) throws -> [TaskRow] {
        var database: OpaquePointer?
        // SQLite also returns a connection if it cannot open the database, and that one needs to be closed as well.
        defer {
            sqlite3_close(database)
        }
        func check(_ result: Int32, expected: Int32 = SQLITE_OK) throws {
            guard result == expected else {
                throw MigrationError(message: String(cString: sqlite3_errmsg(database)))
            }
        }
        try check(sqlite3_open_v2(url.path(percentEncoded: false), &database, SQLITE_OPEN_READONLY, nil))

        var statement: OpaquePointer?
        defer {
            sqlite3_finalize(statement)
        }
        let query = "SELECT Z_PK, ZID, ZPREVIOUSVERSION, ZNEXTVERSION, ZKEY1, ZARGUMENTS1, ZKEY, ZARGUMENTS FROM ZTASK"
        try check(sqlite3_prepare_v2(database, query, -1, &statement, nil))

        func integer(at column: Int32) -> Int64? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_int64(statement, column)
        }
        func string(at column: Int32) throws -> String {
            guard let text = sqlite3_column_text(statement, column) else {
                throw MigrationError(message: "Unexpected NULL in column \(column)")
            }
            return String(cString: text)
        }

        var tasks: [TaskRow] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            tasks.append(TaskRow(
                primaryKey: sqlite3_column_int64(statement, 0),
                taskId: try string(at: 1),
                previousVersion: integer(at: 2),
                nextVersion: integer(at: 3),
                title: try .construct(fromKey: string(at: 4), arguments: string(at: 5)),
                instructions: try .construct(fromKey: string(at: 6), arguments: string(at: 7))
            ))
            result = sqlite3_step(statement)
        }
        try check(result, expected: SQLITE_DONE)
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
        assert(remaining.isEmpty)
        return sorted
    }
    
    consuming func apply(to context: ModelContext) throws {
        for entry in entries {
            let taskId = entry.taskId
            let tasksWithId = try context.fetch(FetchDescriptor<Task>(predicate: #Predicate { $0.id == taskId }))
            precondition(!tasksWithId.isEmpty) // if we have an entry there also must be tasks...
            let task = Array(tasksWithId[0].allVersions)[entry.taskVersion]
            task._updateTitle(entry.title, instructions: entry.instructions)
            try context.save()
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension String.LocalizationValue {
    /// Constructs a `String.LocalizationValue` from its SwiftData SQLite representation (i.e., a `key` String and a JSON-encoded `arguments` Blob)
    fileprivate static func construct(fromKey key: String, arguments: String) throws -> String.LocalizationValue {
        // since arguments is already JSON-encoded, we simply drop it into the JSON string here.
        let json = #"{"key": "\#(key)", "arguments": \#(arguments)}"#
        return try JSONDecoder().decode(String.LocalizationValue.self, from: Data(json.utf8))
    }
}
#endif
