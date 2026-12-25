//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation
import OSLog
import SQLite3
import SwiftData


/// Carries the titles and instructions of tasks over from stores that kept them in a format SwiftData can no longer read.
///
/// Opening such a store with the current model drops the columns of the previous format.
/// The migration therefore copies them into a file before the store is opened, and removes the file once the tasks are saved.
/// If the app is terminated in between, the next launch continues with that file.
@available(iOS 18, macOS 15, watchOS 11, *)
struct IOS26StringLocalizationValuesMigration {
    private struct DatabaseError: Error {
        // periphery:ignore - surfaced through the reflection-based description of the thrown error
        let message: String
    }

    /// The text of one version of a task.
    private struct TaskText: Codable {
        let taskId: String
        /// Tells the versions of a task apart. SwiftData keeps this date when it opens the store.
        let effectiveFrom: Date
        let title: String.LocalizationValue
        let instructions: String.LocalizationValue
    }

    /// The name of the file that keeps the texts until they are saved in the store.
    static let pendingTextsFilename = "pendingIOS26MigrationTexts.json"

    private static let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "Migration")

    private let texts: [TaskText]
    private let pendingTextsUrl: URL

    /// Reads the texts that need to be migrated. Call this before opening the store with SwiftData.
    init(databaseUrl: URL) throws {
        pendingTextsUrl = databaseUrl.deletingLastPathComponent().appending(component: Self.pendingTextsFilename)
        let storedTexts = try Self.readTexts(from: databaseUrl)
        if !storedTexts.isEmpty {
            try JSONEncoder().encode(storedTexts).write(to: pendingTextsUrl, options: .atomic)
            texts = storedTexts
        } else if FileManager.default.fileExists(atPath: pendingTextsUrl.path(percentEncoded: false)) {
            // An earlier launch opened the store without saving the texts.
            let pendingTexts = try Data(contentsOf: pendingTextsUrl)
            do {
                texts = try JSONDecoder().decode([TaskText].self, from: pendingTexts)
            } catch {
                // Throwing the error would fail every later launch as well.
                Self.logger.error("Unable to decode the pending titles and instructions: \(error)")
                texts = []
            }
        } else {
            texts = []
        }
    }

    /// Reads the texts of all tasks, or none if the store doesn't use the previous format.
    ///
    /// A single text that can't be read is skipped, so that it doesn't keep the other tasks from being migrated.
    private static func readTexts(from url: URL) throws -> [TaskText] {
        var database: OpaquePointer?
        var statement: OpaquePointer?
        defer {
            // Both functions accept `nil`. The connection exists even if opening the database failed, and it only closes after its statement.
            sqlite3_finalize(statement)
            sqlite3_close(database)
        }

        func check(_ result: Int32, expecting expected: Int32 = SQLITE_OK) throws {
            guard result == expected else {
                throw DatabaseError(message: String(cString: sqlite3_errmsg(database)))
            }
        }
        func prepare(_ query: String) throws {
            sqlite3_finalize(statement)
            statement = nil
            try check(sqlite3_prepare_v2(database, query, -1, &statement, nil))
        }
        func string(at column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }

        // SQLite can't open a store in WAL mode as read-only if its `-wal` file is missing.
        try check(sqlite3_open_v2(url.path(percentEncoded: false), &database, SQLITE_OPEN_READWRITE, nil))
        try check(sqlite3_exec(database, "PRAGMA query_only = ON", nil, nil, nil))

        try prepare("SELECT count(*) FROM pragma_table_info('ZTASK') WHERE name IN ('ZKEY1', 'ZARGUMENTS1', 'ZKEY', 'ZARGUMENTS')")
        try check(sqlite3_step(statement), expecting: SQLITE_ROW)
        guard sqlite3_column_int(statement, 0) == 4 else {
            return []
        }

        try prepare("SELECT ZID, ZEFFECTIVEFROM, ZKEY1, ZARGUMENTS1, ZKEY, ZARGUMENTS FROM ZTASK")
        var texts: [TaskText] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            if let taskId = string(at: 0),
               let title = String.LocalizationValue(key: string(at: 2), arguments: string(at: 3)),
               let instructions = String.LocalizationValue(key: string(at: 4), arguments: string(at: 5)) {
                texts.append(TaskText(
                    taskId: taskId,
                    effectiveFrom: Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 1)),
                    title: title,
                    instructions: instructions
                ))
            } else {
                logger.error("Unable to read the title and instructions of a task version")
            }
            result = sqlite3_step(statement)
        }
        try check(result, expecting: SQLITE_DONE)
        return texts
    }

    /// Writes the texts back to the tasks. Call this right after opening the store.
    func apply(to context: ModelContext) throws {
        guard !texts.isEmpty else {
            return
        }
        let textsByTaskId = Dictionary(grouping: texts, by: \.taskId)
        for task in try context.fetch(FetchDescriptor<Task>()) {
            guard let text = textsByTaskId[task.id]?.first(where: { $0.effectiveFrom == task.effectiveFrom }) else {
                Self.logger.error("Found no title and instructions for a version of task \(task.id, privacy: .public)")
                continue
            }
            task._updateTitle(text.title, instructions: text.instructions)
        }
        try context.save()
        try FileManager.default.removeItem(at: pendingTextsUrl)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension String.LocalizationValue {
    /// Decodes the previous format, which kept the key as plain text and the arguments as JSON.
    fileprivate init?(key: String?, arguments: String?) {
        guard let key, let arguments, let encodedKey = try? JSONEncoder().encode(key) else {
            return nil
        }
        // The key can contain quotes or line breaks and has to be encoded, while the arguments already are.
        let json = #"{"key": \#(String(decoding: encodedKey, as: UTF8.self)), "arguments": \#(arguments)}"#
        guard let value = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else {
            return nil
        }
        self = value
    }
}
#endif
