//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
package import Foundation


/// Which tasks of a ``Scheduler`` another scheduler shows now, and whose data the ``Scheduler`` contains.
///
/// The ``Scheduler`` keeps moved tasks and their outcomes, but creates no events and no notifications for them any more. An app that doesn't move its tasks
/// has no such record.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct MovedTasks: Codable, Hashable, Sendable {
    /// Someone who has signed in on this device.
    package struct User: Codable, Hashable, Sendable {
        package let id: String
        /// When the user signed in, or `nil` for the first one, to whom everything before that belongs too.
        package let since: Date?
        /// When the last version of each task was created that there was before the user signed in, by the ids of the tasks.
        ///
        /// A version was often created because someone has done something. The date only identifies it, because the clock of the device can have been wrong.
        fileprivate let earlierVersions: [String: Date]

        /// Whether this is the user with an id. Two ids that Swift treats as equal can belong to different users.
        package func hasID(_ id: String) -> Bool {
            self.id.isIdentical(to: id)
        }
    }

    /// The name of the file next to the scheduler's database.
    private static let filename = "moved-tasks.json"

    /// Everyone who has signed in, in this order. What the scheduler records belongs to the last one.
    package private(set) var users: [User] = []
    /// The moved tasks, and how many users had signed in when each of them moved.
    private var moves: [String: Int] = [:]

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
            // It isn't known whose data the scheduler contains, so nobody may get it.
            users = [User(id: "", since: nil, earlierVersions: [:])]
        }
    }

    func write(to directory: URL) throws {
        // The database can be read in the same situations.
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try JSONEncoder().encode(self).write(to: directory.appending(component: Self.filename), options: options)
    }

    package func contains(_ id: String) -> Bool {
        moves[id] != nil
    }

    /// Whether a task had already moved when a user signed in for the first time. They have never seen it in this scheduler.
    package func hadMoved(_ id: String, beforeSignInOf user: String) -> Bool {
        guard let numberOfUsers = moves[id] else {
            return false
        }
        return numberOfUsers <= users.firstIndex { $0.hasID(user) } ?? users.count
    }

    /// Who was signed in when a version of a task was created, or `nil` if nobody has signed in yet.
    ///
    /// - Parameters:
    ///   - index: The position of the version.
    ///   - dates: When all versions of the task were created, in the order in which they replaced each other.
    ///   - task: The id of the task.
    package func owner(ofVersionAt index: Int, in dates: [Date], of task: String) -> User? {
        users.last { user in
            // If the version isn't there any more, the task was deleted and created again since.
            user.earlierVersions[task].flatMap(dates.lastIndex(of:)).map { $0 < index } ?? true
        }
    }

    package mutating func insert(_ id: String) {
        moves[id] = moves[id] ?? users.count
    }

    package mutating func remove(_ id: String) {
        moves[id] = nil
    }

    mutating func removeAll() {
        moves = [:]
    }

    /// Records that a user is signed in now. This changes nothing if they were the last one.
    ///
    /// - Parameter versions: When the last version of each task was created that belongs to earlier users, by the ids of the tasks.
    mutating func userDidSignIn(_ id: String, at date: Date, earlierVersions versions: @autoclosure () throws -> [String: Date]) rethrows {
        if users.last?.hasID(id) != true {
            users.append(User(id: id, since: users.isEmpty ? nil : date, earlierVersions: users.isEmpty ? [:] : try versions()))
        }
    }

    /// Forgets everyone, after the data was deleted. The next user is the first one again.
    mutating func removeUsers() {
        users = []
        moves = moves.mapValues { _ in 0 }
    }
}
#endif
