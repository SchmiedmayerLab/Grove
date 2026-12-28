//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import FirebaseFirestore
import Foundation
import GroveFHIRContract
public import GroveFHIRScheduler
import GroveFoundation


/// Stores the scheduler's resources in Cloud Firestore, so that all devices of a user share them.
///
/// The resources are in two collections below a document of the user, `schedulerServiceRequests` and `schedulerTasks`. Every resource is one document,
/// whose fields have the names that FHIR gives them.
///
/// The backend uses Firestore's own local cache and its queue of unsent writes, so that everything also works offline. This needs Firestore's persistent
/// cache, which is on by default. With an in-memory cache, changes that weren't sent get lost when the app closes.
///
/// - Important: While a device is offline, it can't check whether another one was faster. The server has to do this with the
///     [security rules](<doc:Security-Rules>). Without them, two devices can overwrite each other's changes.
@available(iOS 18, macOS 15, watchOS 11, *)
public actor FirestoreSchedulerBackend: SchedulerBackend {
    /// The two collections. Android and servers use the same names, so they can't be changed.
    enum Collection: String, CaseIterable, Sendable {
        case versions = "schedulerServiceRequests"
        case completions = "schedulerTasks"

        /// The type of the resources in the collection.
        var resourceType: String {
            switch self {
            case .versions: "ServiceRequest"
            case .completions: "Task"
            }
        }

        func contains(_ reference: String) -> Bool {
            reference.hasPrefix(resourceType + "/")
        }
    }

    /// What the backend knows about a collection since it has connected to it.
    private struct Connection {
        /// Listens to the collection as long as it exists.
        var listener: Listener
        /// The listener whose documents have been read completely.
        var readListener: Listener.ID?
        /// Whether the server has confirmed the last result. It hasn't as long as the device is offline.
        var isUpToDate = false
        /// Whether the server has ever confirmed a result.
        var wasUpToDate = false
        /// The resources with changes that the server hasn't confirmed yet.
        var unconfirmed: Set<String> = []
    }

    /// Everything that Firestore reports, in the order in which it happens.
    private enum Event: Sendable {
        case snapshot(QuerySnapshot, Collection, Listener.ID)
        case failure(any Error, Collection, Listener.ID)
        case finished(UnconfirmedCalls.Call.ID, (any Error)?)
        /// Firestore has done everything that it was asked to do before.
        case reached(UUID, (any Error)?)
    }

    /// The connection was closed, for example because the security rules don't let the user read the data.
    struct Disconnected: Error {
        let reason: String
    }

    nonisolated public let subject: String

    private let user: DocumentReference
    private let unconfirmedCalls: Result<UnconfirmedCalls, any Error>
    private let subscribers = BackendSubscribers()
    private let events: AsyncStream<Event>.Continuation

    private var store = ResourceStore()
    private var number = 0
    private var connections: [Collection: Connection] = [:]
    /// The calls of this backend that the server hasn't answered yet.
    private var ownCalls: [UnconfirmedCalls.Call.ID: [SchedulerChange]] = [:]
    /// The calls from earlier starts of the app that the server hadn't answered yet.
    private var earlierCalls: [UnconfirmedCalls.Call] = []
    private var hasReadEarlierCalls = false
    private var waitingForData: [CheckedContinuation<Void, any Error>] = []
    private var waitingForEvents: [UUID: CheckedContinuation<Void, any Error>] = [:]
    /// Only one call may check and change the resources at a time.
    private let saveLock = AsyncSemaphore()
    private let catchUpLock = AsyncSemaphore()

    /// Whether both collections have delivered their documents, from the cache or from the server.
    private var hasData: Bool {
        Collection.allCases.allSatisfy { connections[$0]?.readListener != nil }
    }

    private var snapshot: SchedulerSnapshot {
        store.snapshot(
            number: number,
            isCaughtUp: Collection.allCases.allSatisfy { connections[$0]?.wasUpToDate == true },
            unconfirmed: connections.values.reduce(into: []) { $0.formUnion($1.unconfirmed) }
        )
    }

    /// Creates a backend.
    ///
    /// - Parameters:
    ///   - user: The document of the user, such as `users/1234`. It doesn't have to exist.
    ///   - subject: The reference to the user in the stored resources. By default, it is `Patient/` and the id of the document. It has to be the same on
    ///     all devices and platforms, and must never change.
    public init(user: DocumentReference, subject: String? = nil) {
        self.init(user: user, subject: subject, directory: nil)
    }

    /// - Parameter directory: The directory for the list of unconfirmed calls.
    init(user: DocumentReference, subject: String? = nil, directory: URL?) {
        self.user = user
        self.subject = subject ?? "Patient/\(user.documentID)"
        self.unconfirmedCalls = Result {
            try UnconfirmedCalls(user: "\(user.firestore.app.options.projectID ?? "")/\(user.path)", directory: directory)
        }
        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        self.events = continuation
        Task { [weak self] in
            for await event in events {
                await self?.handle(event)
            }
        }
    }

    nonisolated public func updates() -> AsyncStream<SchedulerBackendUpdate> {
        subscribers.makeStream {
            await self.connect()
            return await self.hasData ? self.snapshot : nil
        } onClose: { [weak self] in
            Task {
                await self?.disconnectIfUnused()
            }
        }
    }

    public func save(_ changes: [SchedulerChange]) async throws -> SchedulerSnapshot {
        await saveLock.wait()
        defer {
            saveLock.signal()
        }
        try await waitForData()
        let updated: [ResourceStore.Entry]
        do {
            updated = try store.result(of: changes)
        } catch let refusal as ResourceStore.Refusal {
            subscribers.send(.problem(.refused(changes, reason: refusal.reason)))
            publish()
            return snapshot
        }
        guard !updated.isEmpty else {
            return snapshot
        }
        let batch = user.firestore.batch()
        for entry in updated {
            if let current = store.entry(entry.reference) {
                batch.updateData(try current.json.firestoreUpdates(to: entry.json), forDocument: document(for: entry.reference))
            } else {
                batch.setData(try entry.json.firestoreFields, forDocument: document(for: entry.reference))
            }
        }
        // The call has to be in the list before Firestore can send it. Otherwise, nobody would notice that it was refused.
        let call = try unconfirmedCalls.get().add(updated)
        ownCalls[call.id] = changes
        commit(batch, for: call.id)
        // This doesn't wait for the server, which can be out of reach for days. Firestore first stores the changes on the device, and then reports them.
        await waitForListeners()
        return snapshot
    }

    private func commit(_ batch: WriteBatch, for call: UnconfirmedCalls.Call.ID) {
        batch.commit { [events] error in
            events.yield(.finished(call, error))
        }
    }

    public func catchUp() async throws -> SchedulerSnapshot {
        await catchUpLock.wait()
        defer {
            catchUpLock.signal()
        }
        connect()
        // While Firestore listens to a query, it answers it with what it already knows, without asking the server. This can be out of date if the app
        // was in the background. A new listener makes it ask, and the server only sends what has changed.
        for collection in Collection.allCases where connections[collection]?.isUpToDate == true {
            connections[collection]?.listener.stop()
            connections[collection]?.listener = listen(to: collection)
            connections[collection]?.isUpToDate = false
        }
        // The listeners were there first, so the backend has read their documents when it gets this answer.
        for collection in Collection.allCases {
            try await waitForEvent { event in
                user.collection(collection.rawValue).getDocuments(source: .server) { [events] _, error in
                    events.yield(.reached(event, error))
                }
            }
        }
        try await waitForData()
        return snapshot
    }

    deinit {
        events.finish()
    }
}


// MARK: Listening

@available(iOS 18, macOS 15, watchOS 11, *)
extension FirestoreSchedulerBackend {
    /// Reports the changes of a collection until it is stopped or released.
    private final class Listener: Identifiable, Sendable {
        // The registration is only used to remove the listener, which Firestore allows on every thread.
        nonisolated(unsafe) private let registration: any ListenerRegistration
        let id: UUID

        init(id: UUID, _ registration: any ListenerRegistration) {
            self.id = id
            self.registration = registration
        }

        func stop() {
            registration.remove()
        }

        deinit {
            registration.remove()
        }
    }

    private func document(for reference: String) -> DocumentReference {
        let collection = Collection.allCases.first { $0.contains(reference) } ?? .versions
        return user.collection(collection.rawValue).document(String(reference.dropFirst(collection.resourceType.count + 1)))
    }

    private func listen(to collection: Collection) -> Listener {
        let id = UUID()
        // Without the changes of the metadata, Firestore doesn't report that the server has confirmed the cached documents.
        let registration = user.collection(collection.rawValue).addSnapshotListener(includeMetadataChanges: true) { [events] snapshot, error in
            if let snapshot {
                events.yield(.snapshot(snapshot, collection, id))
            } else if let error {
                events.yield(.failure(error, collection, id))
            }
        }
        return Listener(id: id, registration)
    }

    private func connect() {
        if !hasReadEarlierCalls, let calls = try? unconfirmedCalls.get().all() {
            earlierCalls = calls.filter { ownCalls[$0.id] == nil }
            hasReadEarlierCalls = true
        }
        for collection in Collection.allCases where connections[collection] == nil {
            connections[collection] = Connection(listener: listen(to: collection))
        }
    }

    private func disconnectIfUnused() {
        guard subscribers.isEmpty else {
            return
        }
        disconnect(reason: "The backend was closed.")
    }

    private func disconnect(reason: String) {
        connections = [:]
        store = ResourceStore()
        earlierCalls = []
        hasReadEarlierCalls = false
        for continuation in waitingForData {
            continuation.resume(throwing: Disconnected(reason: reason))
        }
        waitingForData = []
    }

    private func waitForData() async throws {
        connect()
        if !hasData {
            try await withCheckedThrowingContinuation { waitingForData.append($0) }
        }
    }

    /// Asks Firestore for something, and waits until its answer has arrived. Everything that has happened before was handled then.
    private func waitForEvent(_ ask: (UUID) -> Void) async throws {
        let event = UUID()
        // Firestore can need minutes to notice that a connection doesn't work any more.
        let timeout = Task { [events] in
            try await Task.sleep(for: .seconds(20))
            events.yield(.reached(event, Disconnected(reason: "Firestore hasn't answered in time.")))
        }
        defer {
            timeout.cancel()
        }
        try await withCheckedThrowingContinuation { continuation in
            waitingForEvents[event] = continuation
            ask(event)
        }
    }

    private func handle(_ event: Event) async {
        switch event {
        case let .snapshot(snapshot, collection, listener):
            await read(snapshot, of: collection, from: listener)
        case let .failure(error, collection, listener):
            guard connections[collection]?.listener.id == listener else {
                return
            }
            let reason = "Firestore has closed the connection to '\(collection.rawValue)': \(error.localizedDescription)"
            disconnect(reason: reason)
            subscribers.send(.problem(.disconnected(reason: reason)))
        case let .finished(id, error):
            try? unconfirmedCalls.get().remove(id)
            guard let changes = ownCalls.removeValue(forKey: id), let error else {
                return
            }
            // This needs events, so the backend can't wait for it here.
            Task {
                await report(changes, refusedBecauseOf: error)
            }
        case let .reached(event, error):
            guard let continuation = waitingForEvents.removeValue(forKey: event) else {
                return
            }
            if let error {
                continuation.resume(throwing: error)
            } else {
                continuation.resume()
            }
        }
    }

    /// Reports that the server has refused changes, as soon as the resources show what it has stored instead.
    ///
    /// The change of another device that was faster can arrive after the refusal. Until then, it looks as if nothing was stored.
    private func report(_ changes: [SchedulerChange], refusedBecauseOf error: any Error) async {
        for reference in Set(changes.map(\.reference)) {
            // If the server can't be reached any more, there is nothing better to report.
            try? await waitForEvent { event in
                document(for: reference).getDocument(source: .server) { [events] _, error in
                    events.yield(.reached(event, error))
                }
            }
        }
        await waitForListeners()
        subscribers.send(.problem(.refused(changes, reason: error.localizedDescription)))
        if hasData {
            publish()
        }
    }

    /// Waits until the listeners have reported everything that Firestore knows, and the backend has read it.
    ///
    /// Firestore does everything in order, and an answer from the cache needs no connection.
    private func waitForListeners() async {
        try? await waitForEvent { event in
            user.getDocument(source: .cache) { [events] _, _ in
                events.yield(.reached(event, nil))
            }
        }
    }

    private func read(_ snapshot: QuerySnapshot, of collection: Collection, from listener: Listener.ID) async {
        guard connections[collection]?.listener.id == listener else {
            return
        }
        // The first result of a listener contains all documents, and says nothing about deleted ones.
        let isComplete = connections[collection]?.readListener != listener
        let changes = isComplete ? [] : snapshot.documentChanges(includeMetadataChanges: true)
        let documents = isComplete ? snapshot.documents : changes.filter { $0.type != .removed }.map(\.document)
        let entries = await entries(for: documents, in: collection)
        // The backend can have been closed in the meantime.
        guard connections[collection]?.listener.id == listener else {
            return
        }
        if isComplete {
            let references = Set(entries.map(\.reference))
            store.remove { collection.contains($0) && !references.contains($0) }
            connections[collection]?.unconfirmed = []
        } else {
            let references = Set(changes.filter { $0.type == .removed }.map { collection.reference(of: $0.document) })
            store.remove { references.contains($0) }
            connections[collection]?.unconfirmed.subtract(references)
        }
        store.load(entries)
        connections[collection]?.readListener = listener
        connections[collection]?.isUpToDate = !snapshot.metadata.isFromCache
        if !snapshot.metadata.isFromCache {
            connections[collection]?.wasUpToDate = true
        }
        for document in documents {
            if document.metadata.hasPendingWrites {
                connections[collection]?.unconfirmed.insert(collection.reference(of: document))
            } else {
                connections[collection]?.unconfirmed.remove(collection.reference(of: document))
            }
        }
        guard hasData else {
            return
        }
        for continuation in waitingForData {
            continuation.resume()
        }
        waitingForData = []
        reportEarlierRefusals()
        publish()
    }

    /// Decodes documents. The ones that haven't changed are taken from the store, because decoding takes the most time.
    private func entries(for documents: [QueryDocumentSnapshot], in collection: Collection) async -> [ResourceStore.Entry] {
        let store = store
        return await ConcurrentBuild.map(documents[...], width: ConcurrentBuild.defaultWidth) { (document: QueryDocumentSnapshot) in
            let reference = collection.reference(of: document)
            do throws(UnsupportedValue) {
                let json = try LosslessJSONValue(firestoreValue: document.data())
                if let entry = store.entry(reference), entry.json == json {
                    return entry
                }
                return ResourceStore.Entry(json, storedAs: reference)
            } catch {
                // The rest of the document still says to which task it belongs.
                let json = LosslessJSONValue(readableFirestoreValue: document.data())
                return ResourceStore.Entry(undecodable: json, storedAs: reference, reason: error.reason)
            }
        }
    }

    /// Reports calls from earlier starts of the app that the server has refused in the meantime. Firestore doesn't do this.
    private func reportEarlierRefusals() {
        guard !earlierCalls.isEmpty, Collection.allCases.allSatisfy({ connections[$0]?.isUpToDate == true }) else {
            return
        }
        let unconfirmed = connections.values.reduce(into: Set<String>()) { $0.formUnion($1.unconfirmed) }
        for call in earlierCalls where call.references.isDisjoint(with: unconfirmed) {
            earlierCalls.removeAll { $0.id == call.id }
            try? unconfirmedCalls.get().remove(call.id)
            if !store.contains(call) {
                subscribers.send(.problem(.refused(call.changes, reason: "The server has refused this while the app wasn't running.")))
            }
        }
    }

    private func publish() {
        number += 1
        subscribers.send(.snapshot(snapshot))
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FirestoreSchedulerBackend.Collection {
    fileprivate func reference(of document: DocumentSnapshot) -> String {
        resourceType + "/" + document.documentID
    }
}
