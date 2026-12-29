//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


package import GroveFHIRContract


@available(iOS 18, macOS 15, watchOS 11, *)
extension CustomServerBackend {
    /// What a backend needs from a server: two requests, for one user.
    ///
    /// The section "Custom server" in `docs/fhir-scheduler/backends.md` describes what the server has to do.
    package protocol Server: Sendable {
        /// Stores resources that belong together: all of them, or none.
        ///
        /// If all of them are stored already, exactly like this, nothing happens. So the same request can be sent again if its answer got lost.
        ///
        /// - Throws: ``CustomServerBackend/Failure``, or any other error if the server can't be reached. It isn't known then whether the server has stored
        ///     the resources.
        func store(_ writes: [Write]) async throws

        /// Returns what has changed.
        ///
        /// - Parameter cursor: The cursor of the last page that the device got, or `nil` to get everything.
        /// - Throws: ``CustomServerBackend/Failure``, or any other error if the server can't be reached.
        func changes(after cursor: String?) async throws -> Page
    }

    /// A resource that the server should store.
    package struct Write: Sendable {
        /// The whole resource.
        package let resource: LosslessJSONValue
        /// The status that the stored resource must have. If it is empty, there must not be a resource with this type and id yet.
        package let expectedStatuses: [String]

        package init(resource: LosslessJSONValue, expectedStatuses: [String]) {
            self.resource = resource
            self.expectedStatuses = expectedStatuses
        }
    }

    /// A part of what has changed.
    package struct Page: Sendable {
        /// Every resource that has changed, in the order in which the server has stored them.
        package let resources: [LosslessJSONValue]
        /// Marks the end of this page. Only the server knows what it means.
        package let cursor: String
        /// Whether there is another page.
        package let hasMore: Bool

        package init(resources: [LosslessJSONValue], cursor: String, hasMore: Bool) {
            self.resources = resources
            self.cursor = cursor
            self.hasMore = hasMore
        }
    }

    /// Why a server doesn't do what it is asked to do. Trying again doesn't help.
    package enum Failure: Error, Hashable {
        /// Nothing was stored, because a resource exists already, or has another status than expected, or because the server doesn't accept it.
        case refused(reason: String)
        /// The user may not do this, for example because they have signed out.
        case notAllowed(reason: String)
        /// The server doesn't know the cursor any more, for example after it was restored from a backup. The device has to get everything again.
        case unknownCursor
    }
}
