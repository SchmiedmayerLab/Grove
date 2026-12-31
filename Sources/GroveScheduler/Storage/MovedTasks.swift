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
    /// An event that the user has done, although its outcome was deleted.
    package struct RestoredEvent: Codable, Hashable, Sendable {
        /// When the user did it.
        package let doneAt: Date
        /// The id of the outcome, if it was still there when the event was recorded.
        package let outcome: UUID?

        package init(doneAt: Date, outcome: UUID? = nil) {
            self.doneAt = doneAt
            self.outcome = outcome
        }
    }

    /// A task that another scheduler shows now.
    package struct Move: Codable, Hashable, Sendable {
        /// The id of the task in the other scheduler.
        package let newID: String
        /// The task set of the other scheduler that the task belongs to.
        package let set: String
        /// The number of the enrollment that the task belongs to, if the set is a study. Otherwise, it is 1.
        package let enrollment: Int
        /// When the task moved, or `nil` if this scheduler didn't have it. It has to be hidden anyway, because the app can still register it here.
        package fileprivate(set) var date: Date?
        /// Since when this scheduler has hidden the task. The user has never seen a version that was created later.
        package fileprivate(set) var hiddenSince: Date
        /// What the user did although this scheduler has deleted its outcomes, by the dates from which the first versions of the events were effective.
        ///
        /// This is only decided once, when the task moves. Later, a study can have changed, and what explains the old versions can be deleted. What the user
        /// does on a screen that is still open is added, because it is certain.
        package fileprivate(set) var restoredEvents: [Date: RestoredEvent]

        package init(
            newID: String,
            set: String,
            enrollment: Int = 1,
            date: Date?,
            hiddenSince: Date? = nil,
            restoredEvents: [Date: RestoredEvent] = [:]
        ) {
            self.newID = newID
            self.set = set
            self.enrollment = enrollment
            self.date = date
            self.hiddenSince = hiddenSince ?? date ?? .now
            self.restoredEvents = restoredEvents
        }
    }

    /// The name of the file next to the scheduler's database.
    private static let filename = "moved-tasks.json"

    /// The moved tasks, by their ids in this scheduler.
    package private(set) var moves: [String: Move] = [:]
    /// When the user did something for the last time that was deleted after it had moved, or can have done it, by the ids of the tasks.
    ///
    /// Until then, nothing explains the versions of the tasks that follow them any more.
    package private(set) var lastDeletedOutcomes: [String: Date] = [:]
    /// Whether an earlier record was damaged. It isn't known then which tasks were deleted.
    package private(set) var isIncomplete = false

    /// The ids of the moved tasks.
    package var ids: Set<String> {
        Set(moves.keys)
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

    /// Records that a task has moved. If it is known already, the first date stays, and so do the events that were restored then.
    ///
    /// - Parameters:
    ///   - id: The id of the task in this scheduler.
    ///   - move: Where the task has moved. It is another place if the user has started a study over since.
    package mutating func insert(_ id: String, _ move: Move) {
        guard var known = moves[id], (known.newID, known.set, known.enrollment) == (move.newID, move.set, move.enrollment) else {
            let hiddenSince = moves[id]?.hiddenSince
            moves[id] = move
            moves[id]?.hiddenSince = hiddenSince ?? move.hiddenSince
            return
        }
        known.date = known.date ?? move.date
        moves[id] = known
    }

    /// Records that a moved task is about to be deleted.
    ///
    /// - Parameters:
    ///   - id: The id of the task in this scheduler.
    ///   - date: When the user did it for the last time, or can have done it.
    package mutating func delete(_ id: String, lastDoneAt date: Date) {
        lastDeletedOutcomes[id] = max(date, lastDeletedOutcomes[id] ?? date)
    }

    /// Records that the user has done an event of a moved task in this scheduler. Its outcome can be deleted before the other scheduler has it.
    package mutating func restore(_ event: Date, of id: String, _ restoredEvent: RestoredEvent) {
        moves[id]?.restoredEvents[event] = restoredEvent
    }

    /// Forgets everything about what the user has done, because it was deleted on purpose. The tasks stay hidden.
    mutating func removeOutcomes() {
        moves = moves.mapValues { move in
            // When they moved says something about the last user, and not about the next one.
            Move(newID: move.newID, set: move.set, enrollment: move.enrollment, date: nil, hiddenSince: move.hiddenSince)
        }
        lastDeletedOutcomes = [:]
    }

    /// Shows a task here again.
    package mutating func remove(_ id: String) {
        moves[id] = nil
    }

    /// Shows all tasks here again.
    mutating func removeAll() {
        moves = [:]
    }
}
#endif
