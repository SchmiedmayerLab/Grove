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
    }

    /// The name of the file next to the scheduler's database.
    private static let filename = "moved-tasks.json"

    /// The ids of the moved tasks.
    package var ids: Set<String> = []
    /// Everyone who has signed in, in this order. What the scheduler records belongs to the last one.
    package private(set) var users: [User] = []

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
            users = [User(id: "", since: nil)]
        }
    }

    func write(to directory: URL) throws {
        // The database can be read in the same situations.
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try JSONEncoder().encode(self).write(to: directory.appending(component: Self.filename), options: options)
    }

    /// Records that a user is signed in now. This changes nothing if they were the last one.
    package mutating func userDidSignIn(_ id: String, at date: Date = .now) {
        if users.last?.id != id {
            users.append(User(id: id, since: users.isEmpty ? nil : date))
        }
    }

    /// Forgets everyone, after the data was deleted. The next user is the first one again.
    package mutating func removeUsers() {
        users = []
    }

    /// The user who was signed in at a point in time.
    package func user(at date: Date) -> String? {
        users.last { $0.since.map { $0 <= date } ?? true }?.id
    }
}
#endif
