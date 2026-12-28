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
/// The ``Scheduler`` keeps moved tasks and their outcomes, but creates no events and no notifications for them any more. An app in which nothing has moved
/// has no such record.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct MovedTasks: Codable, Hashable, Sendable {
    /// The name of the file next to the scheduler's database.
    private static let filename = "moved-tasks.json"

    /// The ids of the moved tasks.
    package var ids: Set<String> = []
    /// The user whose data the scheduler contains, because the scheduler itself doesn't know that.
    package var owner: String?

    package init() {}

    /// Reads the record of a scheduler that stores its data in a directory.
    ///
    /// A file that can't be read counts as if nothing had moved. The tasks then move again, which changes nothing that is stored.
    init(in directory: URL) {
        let data = try? Data(contentsOf: directory.appending(component: Self.filename))
        self = data.flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? MovedTasks()
    }

    func write(to directory: URL) throws {
        try JSONEncoder().encode(self).write(to: directory.appending(component: Self.filename), options: .atomic)
    }
}
#endif
