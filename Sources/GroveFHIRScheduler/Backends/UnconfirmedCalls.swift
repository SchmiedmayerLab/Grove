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

    /// The file of a call. Its name contains a number that increases with every call.
    private struct File {
        private static let pathExtension = "json"

        let number: Int
        let id: Call.ID
        let url: URL

        init(number: Int, id: Call.ID, in directory: URL) {
            self.number = number
            self.id = id
            self.url = directory.appendingPathComponent("\(number)_\(id.uuidString)", isDirectory: false).appendingPathExtension(Self.pathExtension)
        }

        /// Returns `nil` for a file that doesn't belong to the list.
        init?(_ url: URL) {
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_").map(String.init)
            guard url.pathExtension == Self.pathExtension, parts.count == 2, let number = Int(parts[0]), let id = UUID(uuidString: parts[1]) else {
                return nil
            }
            self.number = number
            self.id = id
            self.url = url
        }
    }

    /// Where the calls of the user are.
    let directory: URL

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
        ((try? files()) ?? []).compactMap { file in
            guard let data = try? Data(contentsOf: file.url), let resources = try? ResourceBundle.decode(data) else {
                return nil
            }
            return Call(id: file.id, resources: resources)
        }
    }

    /// Adds a call. When this returns, it survives a restart of the app.
    package func add(_ resources: [ResourceStore.Entry]) throws -> Call {
        let call = Call(id: UUID(), resources: resources)
        // The time isn't enough for the order, because the clock of a device can be set back.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let number = (try files().last?.number ?? 0) + 1
        let file = File(number: number, id: call.id, in: directory)
        try ResourceBundle.encode(resources.map(\.json)).write(to: file.url, options: .atomic)
        return call
    }

    /// Removes a call that the server has confirmed or refused.
    package func remove(_ id: Call.ID) {
        for file in (try? files()) ?? [] where file.id == id {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    /// The files of all calls, the oldest first.
    private func files() throws -> [File] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .compactMap(File.init)
            .sorted { $0.number < $1.number }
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
