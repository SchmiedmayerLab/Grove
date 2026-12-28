//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import GroveFHIRContract
package import GroveFHIRScheduler


/// A backend with a server that can be offline, and that sends changes only when it's told to.
@available(iOS 18, macOS 15, watchOS 11, *)
package actor SimulatedServerBackend: FHIRScheduler.Backend {
    package struct Offline: Error {}

    nonisolated package let subject = "Patient/x"

    private let server: SimulatedServer
    private let subscribers = BackendSubscribers()
    package private(set) var isOnline: Bool
    private var confirmed = ResourceStore()
    private var unsent: [[FHIRScheduler.Change]] = []
    private var isCaughtUp = false
    private var sendsBeforeCatchingUp = false
    private var generation = 0
    /// The number of calls that this device has saved.
    package private(set) var numberOfCalls = 0

    private var snapshot: FHIRScheduler.Snapshot {
        var store = confirmed
        for changes in unsent {
            _ = try? store.apply(changes)
        }
        return store.snapshot(generation: generation, isCaughtUp: isCaughtUp, unconfirmed: Set(unsent.joined().map(\.reference)))
    }

    package init(server: SimulatedServer, isOnline: Bool = true) async {
        self.server = server
        self.isOnline = isOnline
        await server.add(self)
    }

    nonisolated package func updates() -> AsyncStream<FHIRScheduler.BackendUpdate> {
        subscribers.makeStream {
            await self.pull()
            return await self.snapshot
        }
    }

    package func save(_ changes: [FHIRScheduler.Change]) -> FHIRScheduler.Snapshot {
        unsent.append(changes)
        numberOfCalls += 1
        return publish()
    }

    package func catchUp() async throws -> FHIRScheduler.Snapshot {
        guard isOnline else {
            throw Offline()
        }
        if sendsBeforeCatchingUp {
            await send()
        }
        confirmed = await server.store
        isCaughtUp = true
        return publish()
    }

    package func pull() async {
        if isOnline {
            confirmed = await server.store
            isCaughtUp = true
            publish()
        }
    }

    /// Goes offline, or online again without sending anything yet.
    package func setOnline(_ isOnline: Bool) async {
        self.isOnline = isOnline
        await pull()
    }

    package func setSendsBeforeCatchingUp(_ sendsBeforeCatchingUp: Bool) {
        self.sendsBeforeCatchingUp = sendsBeforeCatchingUp
    }

    /// Sends the unsent calls to the server. All devices that are online get the result.
    package func send() async {
        guard isOnline else {
            return
        }
        while !unsent.isEmpty {
            let changes = unsent.removeFirst()
            if let reason = await server.receive(changes) {
                subscribers.send(.refused(changes, reason: reason))
            }
        }
        await pull()
        await server.push()
    }

    @discardableResult
    private func publish() -> FHIRScheduler.Snapshot {
        generation += 1
        let snapshot = snapshot
        subscribers.send(.snapshot(snapshot))
        return snapshot
    }
}


/// A server that several devices share. Each device has its own ``SimulatedServerBackend``.
@available(iOS 18, macOS 15, watchOS 11, *)
package actor SimulatedServer {
    package private(set) var store = ResourceStore()
    private var devices: [SimulatedServerBackend] = []
    /// Refuses changes for which this returns `true`.
    private var refusal: (@Sendable (FHIRScheduler.Change) -> Bool)?

    package init() {}

    package func add(_ device: SimulatedServerBackend) {
        devices.append(device)
    }

    package func refuse(_ refusal: (@Sendable (FHIRScheduler.Change) -> Bool)?) {
        self.refusal = refusal
    }

    /// Stores the changes of one call.
    ///
    /// - Returns: Why the changes have no effect, or `nil` if they were stored.
    package func receive(_ changes: [FHIRScheduler.Change]) -> String? {
        if let refusal, changes.contains(where: refusal) {
            return "The rules of the server don't allow this."
        }
        do {
            _ = try store.apply(changes)
        } catch {
            return "\(error)"
        }
        return nil
    }

    /// Stores a resource that someone else has written.
    package func load(_ json: LosslessJSONValue) {
        store.load(json)
    }

    /// Sends the current resources to all devices that are online.
    package func push() async {
        for device in devices {
            await device.pull()
        }
    }
}
