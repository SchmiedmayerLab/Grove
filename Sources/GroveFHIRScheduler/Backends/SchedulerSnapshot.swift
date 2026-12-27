//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import ModelsR4


/// A stored resource that couldn't be decoded.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct UndecodableResource: Hashable, Sendable {
    /// The resource as JSON.
    public var json: Data
    /// Why it couldn't be decoded.
    public var reason: String

    /// Creates an undecodable resource.
    public init(json: Data, reason: String) {
        self.json = json
        self.reason = reason
    }
}


/// All resources of one user that a backend has, at one moment.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct SchedulerSnapshot: Sendable {
    /// Increases with every snapshot of a backend, so that the scheduler can tell which one is newer.
    public var number: Int
    /// All versions of all tasks.
    public var serviceRequests: [ServiceRequest]
    /// All stored `Task` resources.
    public var tasks: [ModelsR4.Task]
    /// Stored resources that couldn't be decoded.
    public var undecodable: [UndecodableResource]
    /// Whether the backend has received everything that the server had when it connected.
    ///
    /// It stays `true` until the backend is closed, also if the connection is lost. A backend without a server is always caught up.
    public var isCaughtUp: Bool
    /// The resources with changes that the server hasn't confirmed yet, as `ServiceRequest/<id>` or `Task/<id>`.
    public var unconfirmed: Set<String>

    /// Creates a snapshot.
    public init(
        number: Int,
        serviceRequests: [ServiceRequest] = [],
        tasks: [ModelsR4.Task] = [],
        undecodable: [UndecodableResource] = [],
        isCaughtUp: Bool = true,
        unconfirmed: Set<String> = []
    ) {
        self.number = number
        self.serviceRequests = serviceRequests
        self.tasks = tasks
        self.undecodable = undecodable
        self.isCaughtUp = isCaughtUp
        self.unconfirmed = unconfirmed
    }
}
