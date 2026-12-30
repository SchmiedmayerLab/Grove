//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_length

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
/// Nothing else in the app may listen to the two collections. Firestore would answer the backend with what the other listener has received last, and the
/// backend couldn't tell whether that is up to date.
///
/// - Important: While a device is offline, it can't check whether another one was faster. The server has to do this with the
///     [security rules](<doc:Security-Rules>). Without them, two devices can overwrite each other's changes.
@available(iOS 18, macOS 15, watchOS 11, *)
public actor FirestoreSchedulerBackend: FHIRScheduler.Backend {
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

    /// The connection to a collection.
    private struct Connection {
        /// Listens to the collection as long as it exists.
        var listener: Listener
        /// The listener whose documents have been read.
        var readListener: Listener.ID?
        /// The listener of which the server has confirmed a result.
        var confirmedListener: Listener.ID?
        /// Whether the server has confirmed the last result. It hasn't as long as the device is offline.
        var isUpToDate = false
    }

    /// A call that the server may not have stored.
    private struct OpenCall {
        let call: UnconfirmedCalls.Call
        let changes: [FHIRScheduler.Change]
        /// Increases with every call, so that a later change of the same resource counts.
        let number: Int
        /// Whether Firestore still has to say what became of the call. It doesn't do this for calls from an earlier start of the app.
        var isWaitingForAnswer: Bool
        /// Why the server has refused the call, if Firestore has said so.
        var refusal: String?
        var isBeingChecked = false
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
    struct Disconnected: Error, CustomStringConvertible {
        let reason: String

        var description: String {
            reason
        }
    }

    nonisolated public let subject: String

    private let user: DocumentReference
    private let unconfirmedCalls: Result<UnconfirmedCalls, any Error>
    private let subscribers = BackendSubscribers()
    private let events: AsyncStream<Event>.Continuation
    private let timeLimit: Duration

    private var store = ResourceStore()
    private var generation = 0
    private var connections: [Collection: Connection] = [:]
    /// The collections of which the server has confirmed a result since the backend was opened.
    private var caughtUpCollections: Set<Collection> = []
    /// The resources with changes that the server hasn't confirmed yet.
    private var unconfirmed: Set<String> = []
    private var openCalls: [UnconfirmedCalls.Call.ID: OpenCall] = [:]
    private var numberOfCalls = 0
    /// Increases when the backend is closed, so that a call that is still running notices that the data of the user is gone.
    private var session = 0
    private var waitingForData: [CheckedContinuation<Void, any Error>] = []
    private var waitingForEvents: [UUID: CheckedContinuation<Void, any Error>] = [:]
    /// Only one call may check and change the resources at a time. The listeners must not be replaced meanwhile, or the call wouldn't see its own changes.
    private let saveLock = AsyncSemaphore()
    private let catchUpLock = AsyncSemaphore()

    /// Whether both collections have delivered their documents, from the cache or from the server.
    private var hasData: Bool {
        Collection.allCases.allSatisfy { connections[$0]?.readListener != nil }
    }

    private var snapshot: FHIRScheduler.Snapshot {
        var store = store
        var unconfirmed = unconfirmed
        // Firestore takes back a refused change right away. The user must not see this before the backend has said why, so the change stays until then.
        var kept: Set<String> = []
        for open in openCalls.values.sorted(by: { $0.number < $1.number }) {
            let isTakenBack = open.refusal != nil || (!open.isWaitingForAnswer && !store.contains(open.call))
            // A later change of the same resource can still be waiting for its answer. It counts too.
            guard isTakenBack || !kept.isDisjoint(with: open.call.references) else {
                continue
            }
            store.load(open.call)
            kept.formUnion(open.call.references)
        }
        unconfirmed.formUnion(kept)
        return store.snapshot(
            generation: generation,
            isCaughtUp: caughtUpCollections.count == Collection.allCases.count,
            unconfirmed: unconfirmed
        )
    }

    nonisolated public var updates: AsyncStream<FHIRScheduler.BackendUpdate> {
        subscribers.makeStream {
            await self.connect()
            return await self.hasData ? self.snapshot : nil
        } onClose: { [weak self] in
            Task {
                await self?.closeIfUnused()
            }
        }
    }

    /// Creates a backend.
    ///
    /// - Parameters:
    ///   - user: The document of the user, such as `users/1234`. It doesn't have to exist.
    ///   - subject: The reference to the user in the stored resources. By default, it is `Patient/` and the id of the document. It has to be the same on
    ///     all devices and platforms, and must never change.
    ///   - database: The name of the Firestore database that contains the document. The app stops if it isn't the right one.
    public init(user: DocumentReference, subject: String? = nil, database: String = "(default)") {
        self.init(user: user, subject: subject, database: database, directory: nil)
    }

    /// - Parameters:
    ///   - directory: The directory for the list of unconfirmed calls.
    ///   - timeLimit: How long to wait for an answer of the server.
    init(
        user: DocumentReference,
        subject: String? = nil,
        database: String = "(default)",
        directory: URL?,
        timeLimit: Duration = .seconds(20)
    ) {
        // Every app and database has its own queue of unsent writes, so each of them needs its own list. Firestore doesn't tell the name of a database.
        let app = user.firestore.app
        precondition(Firestore.firestore(app: app, database: database) === user.firestore, "The document isn't in the database '\(database)'.")
        self.user = user
        self.subject = subject ?? "Patient/\(user.documentID)"
        self.timeLimit = timeLimit
        self.unconfirmedCalls = Result {
            try UnconfirmedCalls(user: "\(app.name)/\(app.options.projectID ?? "")/\(database)/\(user.path)", directory: directory)
        }
        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        self.events = continuation
        Task { [weak self] in
            for await event in events {
                await self?.handle(event)
            }
        }
    }

    public func save(_ changes: [FHIRScheduler.Change]) async throws -> FHIRScheduler.Snapshot {
        let hasSubscribers = !subscribers.isEmpty
        await saveLock.wait()
        defer {
            // The change is still stored if the user has signed out in the meantime, but the connection that this needs must not stay.
            if hasSubscribers {
                closeIfUnused()
            }
            saveLock.signal()
        }
        try await waitForData()
        let session = session
        let updated: [ResourceStore.Entry]
        do {
            updated = try store.result(of: changes)
        } catch let refusal as ResourceStore.Refusal {
            subscribers.send(.refused(changes, reason: refusal.reason))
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
        remember(call, changes: changes, isWaitingForAnswer: true)
        commit(batch, for: call.id)
        // This doesn't wait for the server, which can be out of reach for days. Firestore first stores the changes on the device, and then reports them.
        await waitForListeners()
        if !hasData, session == self.session {
            // The connection was lost in the meantime, so no listener has reported the changes.
            store.load(updated)
            unconfirmed.formUnion(call.references)
            publish()
        }
        return snapshot
    }

    private func commit(_ batch: WriteBatch, for call: UnconfirmedCalls.Call.ID) {
        batch.commit { [events] error in
            events.yield(.finished(call, error))
        }
    }

    public func catchUp() async throws -> FHIRScheduler.Snapshot {
        let hasSubscribers = !subscribers.isEmpty
        await catchUpLock.wait()
        defer {
            catchUpLock.signal()
        }
        func checkIsOpen() throws {
            // The user can sign out while this waits. It must not connect again then, or ask Firestore for anything else.
            guard !hasSubscribers || !subscribers.isEmpty else {
                throw Disconnected(reason: "The backend was closed.")
            }
        }
        try checkIsOpen()
        connect()
        await saveLock.wait()
        do {
            defer {
                saveLock.signal()
            }
            try checkIsOpen()
            replaceListeners()
        }
        // The listeners were there first, so the backend has read their documents when it gets this answer.
        for collection in Collection.allCases {
            try checkIsOpen()
            try await waitForServer { event in
                user.collection(collection.rawValue).getDocuments(source: .server) { [events] _, error in
                    events.yield(.reached(event, error))
                }
            }
        }
        try checkIsOpen()
        try await waitForData()
        return snapshot
    }

    /// Makes Firestore ask the server for changes.
    private func replaceListeners() {
        // While Firestore listens to a query, it answers it with what it already knows, without asking the server. This can be out of date if the app
        // was in the background. A new listener makes it ask, and the server only sends what has changed.
        for collection in Collection.allCases where connections[collection]?.isUpToDate == true {
            connections[collection]?.listener.stop()
            connections[collection]?.listener = listen(to: collection)
            connections[collection]?.isUpToDate = false
        }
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
        guard connections.isEmpty else {
            return
        }
        for collection in Collection.allCases {
            connections[collection] = Connection(listener: listen(to: collection))
        }
        for call in (try? unconfirmedCalls.get().all()) ?? [] where openCalls[call.id] == nil {
            remember(call, changes: call.changes, isWaitingForAnswer: false)
        }
    }

    private func remember(_ call: UnconfirmedCalls.Call, changes: [FHIRScheduler.Change], isWaitingForAnswer: Bool) {
        numberOfCalls += 1
        openCalls[call.id] = OpenCall(call: call, changes: changes, number: numberOfCalls, isWaitingForAnswer: isWaitingForAnswer)
    }

    /// Closes the backend when nobody listens to it any more, and forgets the data of the user.
    private func closeIfUnused() {
        guard subscribers.isEmpty else {
            return
        }
        session += 1
        stopListening(reason: "The backend was closed.")
        store = ResourceStore()
        caughtUpCollections = []
        unconfirmed = []
        openCalls = openCalls.filter(\.value.isWaitingForAnswer)
    }

    /// Ends the connections. The backend keeps what it knows, so that the user doesn't lose anything from sight.
    private func stopListening(reason: String) {
        connections = [:]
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
        try await withCheckedThrowingContinuation { continuation in
            let event = UUID()
            waitingForEvents[event] = continuation
            ask(event)
        }
    }

    /// Asks the server for something, and waits until its answer has arrived, but not too long. Firestore can need minutes to notice that a connection
    /// doesn't work any more.
    private func waitForServer(_ ask: (UUID) -> Void) async throws {
        var timeout: Task<Void, any Error>?
        defer {
            timeout?.cancel()
        }
        try await waitForEvent { event in
            timeout = Task { [events, timeLimit] in
                try await Task.sleep(for: timeLimit)
                events.yield(.reached(event, Disconnected(reason: "Firestore hasn't answered in time.")))
            }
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
            stopListening(reason: reason)
            subscribers.send(.disconnected(reason: reason))
        case let .finished(id, error):
            guard let error else {
                close(id)
                return
            }
            openCalls[id]?.isWaitingForAnswer = false
            openCalls[id]?.refusal = error.localizedDescription
            check(id)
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
        // The first result of a listener contains all documents, and later ones say what has changed.
        let isFirst = connections[collection]?.readListener != listener
        let changes = isFirst ? [] : snapshot.documentChanges(includeMetadataChanges: true)
        let documents = isFirst ? snapshot.documents : changes.filter { $0.type != .removed }.map(\.document)
        let entries = await entries(for: documents, in: collection)
        // The connection can have ended in the meantime.
        guard connections[collection]?.listener.id == listener else {
            return
        }
        let removed = Set(changes.filter { $0.type == .removed }.map { collection.reference(of: $0.document) })
        if !snapshot.metadata.isFromCache, connections[collection]?.confirmedListener != listener {
            // Only the server knows which documents don't exist any more.
            let existing = Set(snapshot.documents.map(collection.reference(of:)))
            store.remove { collection.contains($0) && !existing.contains($0) }
            connections[collection]?.confirmedListener = listener
        }
        store.remove { removed.contains($0) }
        store.load(entries)
        unconfirmed = unconfirmed.filter { !removed.contains($0) && !(isFirst && collection.contains($0)) }
        for document in documents {
            if document.metadata.hasPendingWrites {
                unconfirmed.insert(collection.reference(of: document))
            } else {
                unconfirmed.remove(collection.reference(of: document))
            }
        }
        connections[collection]?.readListener = listener
        connections[collection]?.isUpToDate = !snapshot.metadata.isFromCache
        if !snapshot.metadata.isFromCache {
            caughtUpCollections.insert(collection)
        }
        guard hasData else {
            return
        }
        for continuation in waitingForData {
            continuation.resume()
        }
        waitingForData = []
        checkOpenCalls()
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

    /// Looks for calls that the server has refused. For calls from an earlier start of the app, Firestore doesn't say this.
    private func checkOpenCalls() {
        guard Collection.allCases.allSatisfy({ connections[$0]?.isUpToDate == true }) else {
            return
        }
        for (id, open) in openCalls where !open.isWaitingForAnswer && open.call.references.isDisjoint(with: unconfirmed) {
            if open.refusal == nil, store.contains(open.call) {
                close(id)
            } else {
                check(id)
            }
        }
    }

    private func check(_ id: UnconfirmedCalls.Call.ID) {
        guard openCalls[id]?.isBeingChecked == false else {
            return
        }
        openCalls[id]?.isBeingChecked = true
        // This waits for events, so it can't be a part of handling one.
        Task {
            await reportIfRefused(id)
            openCalls[id]?.isBeingChecked = false
        }
    }

    /// Reports a call that the server has refused, as soon as the resources show what it has stored instead.
    ///
    /// The change of another device that was faster can arrive after the refusal. Until then, it looks as if nothing was stored. If the server can't be
    /// reached, or if nobody listens any more, the call stays in the list and is checked again later.
    private func reportIfRefused(_ id: UnconfirmedCalls.Call.ID) async {
        guard let open = openCalls[id] else {
            return
        }
        let session = session
        for reference in open.call.references {
            guard session == self.session else {
                return
            }
            // This also fails if another user has signed in. Firestore then hides changes that it hasn't sent yet, which looks as if they were refused.
            guard (try? await waitForServer({ event in
                document(for: reference).getDocument(source: .server) { [events] _, error in
                    events.yield(.reached(event, error))
                }
            })) != nil else {
                return
            }
        }
        await saveLock.wait()
        defer {
            saveLock.signal()
        }
        guard session == self.session else {
            return
        }
        await waitForListeners()
        guard session == self.session, hasData, !subscribers.isEmpty, open.call.references.isDisjoint(with: unconfirmed) else {
            return
        }
        close(id)
        if let reason = open.refusal ?? (store.contains(open.call) ? nil : "The server has refused this while the app wasn't running.") {
            subscribers.send(.refused(open.changes, reason: reason))
            publish()
        }
    }

    /// Forgets a call when it is clear what became of it.
    private func close(_ id: UnconfirmedCalls.Call.ID) {
        openCalls[id] = nil
        try? unconfirmedCalls.get().remove(id)
    }

    private func publish() {
        generation += 1
        subscribers.send(.snapshot(snapshot))
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FirestoreSchedulerBackend.Collection {
    fileprivate func reference(of document: DocumentSnapshot) -> String {
        resourceType + "/" + document.documentID
    }
}
