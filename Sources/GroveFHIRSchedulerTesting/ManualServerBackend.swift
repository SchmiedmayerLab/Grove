//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


package import GroveFHIRScheduler


/// A ``CustomServerBackend`` that sends changes only when a test tells it to, so that the test decides what happens in which order.
///
/// The user is `Patient/x`.
@available(iOS 18, macOS 15, watchOS 11, *)
package actor ManualServerBackend: FHIRScheduler.Backend {
    private let server: TestServer
    private let connection: TestServer.Connection
    private let backend: CustomServerBackend
    private var sendsBeforeCatchingUp = false
    /// The number of calls that this device has saved.
    package private(set) var numberOfCalls = 0

    package var isOnline: Bool {
        connection.isOnline
    }

    nonisolated package var subject: String {
        backend.subject
    }

    nonisolated package var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
        let updates = backend.updates
        Task {
            await pull()
        }
        return updates
    }

    package init(server: TestServer, isOnline: Bool = true) async {
        self.server = server
        self.connection = TestServer.Connection(to: server, isOnline: isOnline)
        self.backend = CustomServerBackend(subject: "Patient/x", server: connection.client(), directory: nil, isAutomatic: false)
        await server.add(self)
    }

    @discardableResult
    package func save(_ changes: [FHIRScheduler.Change]) async throws -> FHIRScheduler.Snapshot {
        numberOfCalls += 1
        return try await backend.save(changes)
    }

    package func catchUp() async throws -> FHIRScheduler.Snapshot {
        if sendsBeforeCatchingUp {
            await send()
        }
        return try await backend.catchUp()
    }

    /// Gets what is new on the server, if the device is online.
    package func pull() async {
        _ = try? await backend.catchUp()
    }

    /// Goes offline, or online again without sending anything yet.
    package func setOnline(_ isOnline: Bool) async {
        connection.isOnline = isOnline
        await pull()
    }

    package func setSendsBeforeCatchingUp(_ sendsBeforeCatchingUp: Bool) {
        self.sendsBeforeCatchingUp = sendsBeforeCatchingUp
    }

    /// Sends the unsent calls to the server. All devices that are online get the result.
    package func send() async {
        try? await backend.exchange()
        await server.push()
    }
}
