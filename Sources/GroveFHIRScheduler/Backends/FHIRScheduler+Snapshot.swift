//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
package import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// All resources of one user that a backend has, at one moment.
    ///
    /// Only the backends of Grove can create it.
    public struct Snapshot: Sendable {
        /// A stored resource that couldn't be decoded.
        package struct UndecodableResource: Hashable, Sendable {
            /// The resource as JSON.
            package let json: Data
            /// Why it couldn't be decoded.
            package let reason: String

            package init(json: Data, reason: String) {
                self.json = json
                self.reason = reason
            }
        }

        /// Increases with every snapshot of a backend, so that the scheduler can tell which one is newer.
        package let generation: Int
        /// All versions of all tasks.
        package let serviceRequests: [ServiceRequest]
        /// All stored `Task` resources.
        package let tasks: [ModelsR4.Task]
        /// Stored resources that couldn't be decoded.
        package let undecodable: [UndecodableResource]
        /// Whether the backend has received everything that the server had when it connected.
        ///
        /// It stays `true` until the backend is closed, also if the connection is lost. A backend without a server is always caught up.
        package let isCaughtUp: Bool
        /// The resources with changes that the server hasn't confirmed yet, as `ServiceRequest/<id>` or `Task/<id>`.
        package let unconfirmed: Set<String>

        package init(
            generation: Int,
            serviceRequests: [ServiceRequest] = [],
            tasks: [ModelsR4.Task] = [],
            undecodable: [UndecodableResource] = [],
            isCaughtUp: Bool = true,
            unconfirmed: Set<String> = []
        ) {
            self.generation = generation
            self.serviceRequests = serviceRequests
            self.tasks = tasks
            self.undecodable = undecodable
            self.isCaughtUp = isCaughtUp
            self.unconfirmed = unconfirmed
        }
    }
}
