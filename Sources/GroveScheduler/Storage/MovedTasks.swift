//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
import Foundation


/// Which tasks of a ``Scheduler`` another scheduler shows now.
///
/// The ``Scheduler`` creates no events and no notifications for them any more, also if the app registers them again. An app that doesn't move its tasks has no
/// such record.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct MovedTasks: Codable, Hashable, Sendable {
    /// A task that another scheduler shows now.
    package struct Move: Codable, Hashable, Sendable {
        /// The id of the task in the other scheduler.
        package fileprivate(set) var newID: String
        /// The task set of the other scheduler that the task belongs to.
        package fileprivate(set) var set: String
        /// When the task moved, or `nil` if this scheduler didn't have it. It has to be hidden anyway, because the app can still register it here.
        package fileprivate(set) var date: Date?
        /// Whether the other scheduler has stored everything safely, so that the task is deleted.
        ///
        /// This can be interrupted. What is left then doesn't tell any more what the user has done.
        package fileprivate(set) var isFinished = false
    }

    /// The name of the file next to the scheduler's database.
    private static let filename = "moved-tasks.json"

    /// The moved tasks, by their ids in this scheduler.
    package private(set) var moves: [String: Move] = [:]
    /// Whether an earlier record was damaged. It isn't known then which tasks were deleted.
    package private(set) var isIncomplete = false

    /// The ids of the moved tasks.
    package var ids: Set<String> {
        Set(moves.keys)
    }

    /// The ids of the moved tasks that are deleted.
    package var finished: Set<String> {
        Set(moves.filter(\.value.isFinished).keys)
    }

    package init() {}

    /// Reads the record of a scheduler that stores its data in a directory.
    ///
    /// - Throws: An error if there is a record, but it can't be read now, for example because the device is locked.
    init(in directory: URL) throws {
        let file = directory.appending(component: Self.filename)
        guard FileManager.default.fileExists(atPath: file.path) else {
            return
        }
        let data = try Data(contentsOf: file)
        do {
            self = try JSONDecoder().decode(Self.self, from: data)
        } catch {
            // The tasks move once more. This changes nothing in the other scheduler, which has them already.
            isIncomplete = true
        }
    }

    func write(to directory: URL) throws {
        // The database can be read in the same situations.
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try JSONEncoder().encode(self).write(to: directory.appending(component: Self.filename), options: options)
    }

    /// Records that a task has moved. If it is known already, the first date stays.
    ///
    /// - Parameters:
    ///   - id: The id of the task in this scheduler.
    ///   - newID: Its id in the other scheduler. It is another one if the user has started a study over since. The date is a new one then.
    ///   - set: The task set of the other scheduler that the task belongs to.
    ///   - date: When the task moved, or `nil` if this scheduler doesn't have it.
    package mutating func insert(_ id: String, as newID: String, in set: String, at date: Date?) {
        // What was deleted already stays deleted, also if the task has another id now.
        var move = moves[id] ?? Move(newID: newID, set: set, date: date)
        move.date = move.newID == newID ? move.date ?? date : date
        move.newID = newID
        move.set = set
        moves[id] = move
    }

    package mutating func finish(_ id: String) {
        moves[id]?.isFinished = true
    }

    /// Shows a task here again, unless it is deleted already.
    package mutating func remove(_ id: String) {
        if moves[id]?.isFinished == false {
            moves[id] = nil
        }
    }
}
#endif
