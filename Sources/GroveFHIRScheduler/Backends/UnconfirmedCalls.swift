//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
import GroveFoundation
import ModelsR4


/// The calls to ``FHIRScheduler/Backend/save(_:)`` that a server hasn't confirmed yet, in files on the device.
///
/// A server can refuse a call while the app isn't running. The backend only notices this if it still knows what it wanted to store.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct UnconfirmedCalls: Sendable {
    /// The changes of one call.
    package struct Call: Identifiable, Sendable {
        package let id: UUID
        /// The resources that the call changes, in their new form.
        package let resources: [ResourceStore.Entry]

        /// The types and ids of the resources that the call changes, such as `Task/1234`.
        package var references: Set<String> {
            Set(resources.map(\.reference))
        }

        /// The changes, as far as they can be told from the resources.
        package var changes: [FHIRScheduler.Change] {
            resources.compactMap(FHIRScheduler.Change.init(leadingTo:))
        }

        package init(id: UUID = UUID(), resources: [ResourceStore.Entry]) {
            self.id = id
            self.resources = resources
        }
    }

    private static let fileExtension = "json"

    private let directory: URL

    /// Opens the list of a user. Every call has its own file, so that two backends of the same user can't damage each other's list.
    ///
    /// - Parameters:
    ///   - user: A text that identifies the user and the server.
    ///   - directory: The directory for the lists of all users. By default, it is in the app's Application Support directory.
    package init(user: String, directory: URL? = nil) throws {
        self.directory = try (directory ?? StorageNamespace.app.directory(StorageNamespace.Component("FHIRTasks")))
            .appendingPathComponent("Unconfirmed", isDirectory: true)
            .appendingPathComponent(DerivedID.make(from: [user]), isDirectory: true)
    }

    /// Reads all calls, the oldest first. A file that can't be read is left out and stays.
    package func all() -> [Call] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey])) ?? []
        let calls = files.compactMap { file -> (date: Date, call: Call)? in
            guard file.pathExtension == Self.fileExtension, let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: file), let resources = try? ResourceBundle.decode(data) else {
                return nil
            }
            let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate
            return (date ?? .distantPast, Call(id: id, resources: resources))
        }
        return calls.sorted { $0.date < $1.date }.map(\.call)
    }

    /// Adds a call. When this returns, it survives a restart of the app.
    package func add(_ resources: [ResourceStore.Entry]) throws -> Call {
        let call = Call(id: UUID(), resources: resources)
        let file = file(of: call.id)
        try FileManager.default.prepareForWriting(to: file)
        try ResourceBundle.encode(resources.map(\.json)).write(to: file, options: .atomic)
        return call
    }

    /// Removes a call that the server has confirmed or refused.
    package func remove(_ id: Call.ID) {
        try? FileManager.default.removeItem(at: file(of: id))
    }

    private func file(of id: Call.ID) -> URL {
        directory.appendingPathComponent(id.uuidString, isDirectory: false).appendingPathExtension(Self.fileExtension)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ResourceStore {
    /// Stores everything that a call wanted to store.
    package mutating func load(_ call: UnconfirmedCalls.Call) {
        load(call.resources)
    }

    /// Whether everything that a call wanted to store is there, no matter who has stored it.
    package func contains(_ call: UnconfirmedCalls.Call) -> Bool {
        call.resources.allSatisfy { wanted in
            guard let stored = json(of: wanted.reference) else {
                return false
            }
            // A status changes only once, so a resource that the call has created can have another one by now.
            return wanted.isNew || stored["status"] == wanted.json["status"]
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ResourceStore.Entry {
    /// Whether the resource has the status with which it is created.
    fileprivate var isNew: Bool {
        [RequestStatus.active.rawValue, TaskStatus.completed.rawValue, TaskStatus.cancelled.rawValue].contains(json["status"]?.text)
    }

    /// The status that the stored resource must have before it becomes this one, or nothing if there must not be one yet.
    ///
    /// These are the rules by which ``ResourceStore`` applies changes. A server can check them without knowing what a task is.
    package var statusesBefore: [String] {
        if isNew {
            []
        } else if reference.hasPrefix("Task/") {
            [TaskStatus.completed.rawValue, TaskStatus.cancelled.rawValue]
        } else {
            [RequestStatus.active.rawValue]
        }
    }
}
