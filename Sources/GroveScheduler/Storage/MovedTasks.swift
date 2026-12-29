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
    /// The name of the file next to the scheduler's database.
    private static let filename = "moved-tasks.json"

    /// The ids that the moved tasks have in the other scheduler, by their ids in this one.
    package private(set) var newIDs: [String: String] = [:]
    /// The ids of the moved tasks that the other scheduler doesn't need any more, because it has stored everything safely.
    ///
    /// They are deleted. This can be interrupted, and what is left then doesn't tell any more what the user has done.
    package private(set) var finished: Set<String> = []

    /// The ids of the moved tasks.
    package var ids: Set<String> {
        Set(newIDs.keys)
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
        // If it is damaged, the tasks move once more. This changes nothing in the other scheduler, which has them already.
        self = (try? JSONDecoder().decode(Self.self, from: data)) ?? MovedTasks()
    }

    func write(to directory: URL) throws {
        // The database can be read in the same situations.
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try JSONEncoder().encode(self).write(to: directory.appending(component: Self.filename), options: options)
    }

    package mutating func insert(_ id: String, as newID: String) {
        newIDs[id] = newID
    }

    package mutating func finish(_ id: String) {
        finished.insert(id)
    }

    package mutating func remove(_ id: String) {
        newIDs[id] = nil
        finished.remove(id)
    }
}
#endif
