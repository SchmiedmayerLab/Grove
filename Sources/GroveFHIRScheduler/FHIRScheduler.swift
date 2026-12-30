//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_length

public import Foundation
public import Grove
import GroveFHIRContract
import GroveFoundation
// Only this type, because ModelsR4 also has an `Observation`, which hides the module that `@Observable` needs.
public import struct ModelsR4.CodeableConcept
public import class ModelsR4.Reference
public import Observation


/// Schedules tasks that the user should do, and records when they were done.
///
/// ```swift
/// let scheduler = FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks", backend: OnDeviceSchedulerBackend())
///
/// try await scheduler.setTasks(
///     [TaskDefinition(id: "bp", title: .init(localized: "Measure your blood pressure"), schedule: .weekly(on: .monday, at: "09:00"))],
///     of: .main,
///     revision: 1
/// )
///
/// for occurrence in scheduler.occurrences(on: LocalDate(.now)) {
///     print(occurrence.title.localized(), occurrence.state)
/// }
/// ```
///
/// The scheduler shows the data of one user at a time. All of it is stored by a ``FHIRScheduler/Backend`` as FHIR resources. SwiftUI views that call
/// ``occurrences(on:)`` update when something changes, also if the change comes from another device.
///
/// ## Topics
///
/// ### Connecting
/// - ``init(identifierSystem:backend:)``
/// - ``connect(to:)``
/// - ``disconnect()``
/// - ``loadingState-swift.property``
/// - ``isConnected``
/// - ``isCaughtUp``
/// - ``pendingChanges``
/// - ``refresh()``
///
/// ### Setting the tasks
/// - ``TaskSet``
/// - ``setTasks(_:of:revision:run:)``
/// - ``end(_:run:on:)``
///
/// ### Showing and completing tasks
/// - ``occurrences(on:)``
/// - ``occurrences(in:)``
/// - ``occurrence(_:)``
/// - ``complete(_:result:)``
/// - ``undoCompletion(of:)``
/// - ``skip(_:reason:)``
/// - ``undoSkipping(_:)``
///
/// ### Problems
/// - ``issues``
@available(iOS 18, macOS 15, watchOS 11, *)
@Observable
@MainActor
public final class FHIRScheduler: Module, EnvironmentAccessible {
    /// What happened to a call that registers or ends a task set.
    public enum TaskSetStatus: Hashable, Sendable {
        /// The scheduler has compared the task set with what is stored, and has stored the changes that were needed.
        ///
        /// If a change was needed but wasn't possible, it is in ``FHIRScheduler/issues``. An example is a task that has changed although the revision hasn't.
        case done
        /// The changes will be made later. The server can't be reached, it hasn't confirmed earlier changes yet, or no user is signed in.
        ///
        /// The scheduler makes the changes by itself as soon as it can.
        case waiting
        /// No more changes are made, because the user signed out or a later call for the same task set replaced this one. Some can have been stored already.
        case cancelled
    }

    /// A run of a task set that is over.
    package struct EndedRun: Hashable, Sendable {
        let run: Int
        /// The first day on which the tasks don't apply any more.
        let date: LocalDate

        package init(run: Int, date: LocalDate) {
            self.run = run
            self.date = date
        }
    }

    /// A connection to the data of one user.
    ///
    /// Everything that waits belongs to a connection. A call that was started for one user therefore never continues with the data of the next one,
    /// and a backend that never answers can't block the next user (B8).
    final class Connection: Sendable {
        let backend: any Backend
        /// Is sent when the data of the user is there, or when the connection ends before that.
        let hasData = OneTimeSignal()
        /// Is sent when the backend has reported for the first time that the data is there or can't be read, or when the connection ends before that.
        let hasAnswered = OneTimeSignal()
        let operationsLock = AsyncSemaphore()
        let completionsLock = AsyncSemaphore()

        init(_ backend: any Backend) {
            self.backend = backend
        }
    }

    /// Why the scheduler catches up with the server.
    private enum Trigger {
        /// The app has called ``refresh()``, or it is time to try again.
        case refresh
        /// The app has registered or ended a task set.
        case operation
        /// The backend has sent something new.
        case snapshot
    }

    /// What became of the changes that an operation needs.
    private enum Outcome {
        case complete
        /// Some of them had no effect, because another device was faster. The scheduler has to decide again.
        case refused
        /// Some of them never have an effect, because the server doesn't allow them.
        case blocked
    }

    /// Something that the app wants to do with a task set.
    private struct Operation {
        enum Kind {
            case register([TaskDefinition], as: TaskSetRevision, from: (any EarlierScheduler)?)
            case end(run: Int, date: LocalDate)
            /// Imports what another scheduler has recorded for the tasks of the set.
            case importCompletions(from: any EarlierScheduler)
        }

        let id = UUID()
        let set: String
        var kind: Kind

        var isImport: Bool {
            if case .importCompletions = kind { true } else { false }
        }
    }

    /// The system of the identifiers of all tasks that are registered with this scheduler.
    public let identifierSystem: String

    /// The reference to the user who is signed in.
    private(set) var user: String?
    private var state = SchedulerState()
    /// The latest snapshot without its resources.
    private var snapshot: Snapshot?
    private var taskSetIssues: [String: [Issue]] = [:]
    /// What couldn't become a task, by the URI of the task set.
    private var leftOutTasks: [String: [Issue]] = [:]
    private var backendIssues: [Issue] = []

    @ObservationIgnored private let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "FHIRScheduler")
    @ObservationIgnored let environment: Environment
    #if canImport(Darwin)
    // Grove only provides it when it configures the scheduler, so everything else uses `reminders`.
    @ObservationIgnored @Dependency(TaskReminders.self) private var remindersModule
    @ObservationIgnored private var reminders: TaskReminders?
    #endif
    /// The backend to connect to when Grove configures the module.
    @ObservationIgnored private var initialBackend: (any Backend)?
    @ObservationIgnored private var connection: Connection?
    /// Is sent when the app has said whether someone is signed in.
    @ObservationIgnored private let knowsUser = OneTimeSignal()
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    /// Operations that wait for the server, in the order in which they have to run.
    @ObservationIgnored private var waitingOperations: [Operation] = []
    /// Operations that have run. They run again if another device was faster.
    @ObservationIgnored private var finishedOperations: [Operation] = []
    /// The task sets with a run that the server doesn't allow to end. Their next run waits until that run has ended, for example by another device.
    ///
    /// The scheduler doesn't try again by itself. It looks again when the app changes a task set or refreshes, and sends the refused changes again only
    /// after the app was started again.
    @ObservationIgnored private var blockedTaskSets: Set<String> = []
    /// The number of calls to ``beginPreparing()``.
    @ObservationIgnored private(set) var numberOfPreparations = 0
    /// The last of these calls that belongs to a user who has signed out since.
    @ObservationIgnored private var lastDiscardedPreparation = 0
    /// The last of these calls that has registered or ended a task set.
    @ObservationIgnored private var lastPreparations: [String: Int] = [:]
    /// The operations whose callers are waiting for a result.
    @ObservationIgnored private var awaitedOperations: Set<UUID> = []
    /// What the app has registered for the current user, by the URI of the task set.
    @ObservationIgnored private var registeredTasks: [String: (definitions: [TaskDefinition], revision: TaskSetRevision)] = [:]
    @ObservationIgnored private var results: [UUID: Result<Void, any Error>] = [:]
    /// The task sets for which another device was faster. Their operations have to run again.
    @ObservationIgnored private var taskSetsToRunAgain: Set<String> = []
    /// How often the same changes to versions were refused.
    @ObservationIgnored private var refusals: [[String]: Int] = [:]
    /// Refused changes to completions, until a snapshot shows what is really stored.
    @ObservationIgnored private var refusedCompletions: [(changes: [Change], reason: String)] = []
    /// How often the backend has lost its connection. Without a new one, nothing arrives any more.
    @ObservationIgnored private var numberOfLostConnections = 0
    /// How many of these losses happened before the last time that the server has answered.
    @ObservationIgnored private var numberOfRestoredConnections = 0
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var numberOfFailures = 0
    /// Whether changes couldn't be stored on this device. A snapshot is no reason to try again then.
    @ObservationIgnored private var hasFailedToSave = false

    /// Whether the scheduler is connected to the data of a user.
    public var isConnected: Bool {
        snapshot != nil
    }

    /// The tasks and completions of the user, or `nil` as long as they aren't there.
    var connectedState: SchedulerState? {
        isConnected ? state : nil
    }

    /// Whether everything that the server had when the scheduler connected has arrived on this device.
    ///
    /// Until then, tasks and completions can be missing, for example after the app was reinstalled.
    public var isCaughtUp: Bool {
        snapshot?.isCaughtUp ?? false
    }

    /// Whether versions of tasks of the user are stored, also if they are over. A completion can arrive before its task.
    var hasTasks: Bool {
        state.histories.values.contains { !$0.versions.isEmpty }
    }

    /// The ids of everything that is stored about occurrences, also of undone completions.
    package var recordIDs: Set<String> {
        state.recordIDs
    }

    /// The resources with changes that the server hasn't confirmed yet, such as `Task/1234`.
    public var pendingChanges: Set<String> {
        snapshot?.unconfirmed ?? []
    }

    /// Everything that the app should know about, such as resources that aren't supported.
    ///
    /// Issues disappear when their cause is gone. Refused changes stay until the user signs out or the app starts again.
    public var issues: [Issue] {
        let issues = [taskSetIssues, leftOutTasks].flatMap { $0.sorted { $0.key < $1.key }.flatMap(\.value) }
        return state.unsupported.map { .unsupported($0) } + issues + backendIssues
    }

    /// Creates a scheduler.
    ///
    /// - Parameters:
    ///   - identifierSystem: The URL of the app's task identifiers, such as `https://example.org/my-app/tasks`. It has to be the same on all
    ///     platforms, and must never change. The app stops if it contains spaces or characters that have to be escaped in a URL.
    ///   - backend: The backend to connect to. An app with accounts leaves it out, and calls ``connect(to:)`` when the user signs in.
    public convenience init(identifierSystem: String, backend: (any Backend)? = nil) {
        self.init(identifierSystem: identifierSystem, backend: backend, environment: Environment())
    }

    init(identifierSystem: String, backend: (any Backend)? = nil, environment: Environment) {
        precondition(
            identifierSystem.isCanonicalURI,
            "'\(identifierSystem)' can't be the system of task identifiers. It has to be a URL without spaces and special characters."
        )
        self.identifierSystem = identifierSystem
        self.initialBackend = backend
        self.environment = environment
    }

    @_documentation(visibility: internal)
    public func configure() {
        #if canImport(Darwin)
        use(remindersModule)
        remindersModule.start(for: self)
        #endif
        connectToInitialBackend()
    }

    #if canImport(Darwin)
    /// Sets who has to know about changes. Tests do this without Grove.
    func use(_ reminders: TaskReminders) {
        self.reminders = reminders
    }
    #endif

    deinit {
        updatesTask?.cancel()
        retryTask?.cancel()
    }
}


// MARK: Connecting

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// Connects to the data of a user, for example when they sign in, and waits until their tasks are there.
    ///
    /// This closes an existing connection first, as ``disconnect()`` does. The data of the user before is gone as soon as this is called, and not only when
    /// it returns. Task sets that were registered while the scheduler wasn't connected are registered for this user.
    ///
    /// It doesn't wait for the server if there is data on the device, so ``isCaughtUp`` can still be `false`. It also returns if the data can't be read.
    /// ``isConnected`` is `false` then, and the scheduler goes on trying as long as the user is signed in.
    ///
    /// - Parameter backend: The backend that stores the user's data.
    /// - Throws: A `CancellationError` if the user signs out or another one signs in before this has finished, so that the code after it doesn't run for the
    ///     wrong user. It also throws one if the calling task is cancelled, but the scheduler stays connected then.
    public func connect(to backend: any Backend) async throws(CancellationError) {
        let connection = startConnecting(to: backend)
        await connection.hasAnswered.wait()
        guard self.connection === connection, !Task.isCancelled else {
            throw CancellationError()
        }
    }

    /// Connects to the data of a user, without waiting for it.
    @discardableResult
    func startConnecting(to backend: any Backend) -> Connection {
        if connection != nil {
            disconnect()
        }
        initialBackend = nil
        let connection = Connection(backend)
        self.connection = connection
        user = backend.subject
        // The stream has to be open before anyone can use the connection. Otherwise, a refusal could get lost.
        let updates = backend.updates
        updatesTask = Task { [weak self] in
            for await update in updates {
                guard let self else {
                    return
                }
                await self.handle(update, from: connection)
            }
        }
        knowsUser.send()
        return connection
    }

    /// Connects to the backend that the scheduler was created with. Grove does this when it configures the scheduler, but it can be used without Grove.
    private func connectToInitialBackend() {
        if let initialBackend, connection == nil {
            startConnecting(to: initialBackend)
        }
    }

    /// Disconnects from the data of the user, for example when they sign out. This removes it from memory, and deletes nothing.
    ///
    /// Task sets that were registered for this user are forgotten, also those that are still waiting. Register them again for the next user.
    ///
    /// This also removes the reminders of the user, including those that they haven't seen yet. So don't call it when the app starts and is about to connect.
    /// If nobody is signed in when the app starts, for example because the server has ended the session, call this as well. Otherwise, the reminders from
    /// before stay.
    public func disconnect() {
        knowsUser.send()
        updatesTask?.cancel()
        updatesTask = nil
        connection?.hasData.send()
        connection?.hasAnswered.send()
        connection = nil
        user = nil
        snapshot = nil
        state = SchedulerState()
        taskSetIssues = [:]
        leftOutTasks = [:]
        backendIssues = []
        waitingOperations = []
        finishedOperations = []
        registeredTasks = [:]
        taskSetsToRunAgain = []
        blockedTaskSets = []
        lastDiscardedPreparation = numberOfPreparations
        lastPreparations = [:]
        refusals = [:]
        refusedCompletions = []
        numberOfLostConnections = 0
        numberOfRestoredConnections = 0
        stopRetrying()
        #if canImport(Darwin)
        reminders?.userDidSignOut()
        #endif
    }

    /// Asks the server for everything that it has now, and updates the reminders.
    ///
    /// Call this whenever the system wakes up the app in the background, so that the device learns what the user did on other devices.
    ///
    /// An app with accounts can still be about to call ``connect(to:)`` then. This waits up to ten seconds for it, unless the app has called
    /// ``disconnect()``.
    ///
    /// - Returns: Whether the server could be reached. If not, the reminders are updated with what is stored on this device. It is also `false` if nobody is
    ///     signed in.
    @discardableResult
    public func refresh() async -> Bool {
        connectToInitialBackend()
        await knowsUser.wait(atMost: environment.connectionTimeout)
        guard let connection else {
            return false
        }
        // The server can need longer to answer than the system lets the app run in the background, and the app can need long to decide about a reminder.
        // So the scheduler asks the server and updates the reminders with the stored data at the same time.
        async let isUpdated: Void = updateReminders(for: connection)
        let isCaughtUp = await catchUpAndRunOperations(.refresh)
        await isUpdated
        await updateReminders(for: connection)
        return isCaughtUp && self.connection === connection
    }

    /// Updates the reminders of a user as soon as their data is there, which can take a moment after the start of the app.
    private func updateReminders(for connection: Connection) async {
        #if canImport(Darwin)
        await connection.hasData.wait(atMost: environment.connectionTimeout)
        if self.connection === connection {
            await reminders?.update()
        }
        #endif
    }

    private func handle(_ update: BackendUpdate, from connection: Connection) async {
        guard self.connection === connection else {
            return
        }
        switch update {
        case .snapshot(let snapshot):
            await apply(snapshot, from: connection)
            guard self.connection === connection else {
                return
            }
            for refusal in refusedCompletions where refusal.changes.allSatisfy({ $0.isDecided(in: snapshot) }) {
                let remaining = refusal.changes.filter { !$0.isStored(in: snapshot) }
                if remaining.count == refusal.changes.count {
                    report(.refused(remaining, reason: refusal.reason))
                } else if !remaining.isEmpty {
                    // Only an import stores several completions in one call. It was refused because some of them were there already, so the others go again.
                    runImportsAgain()
                }
            }
            refusedCompletions.removeAll { $0.changes.allSatisfy { $0.isDecided(in: snapshot) } }
        case let .refused(changes, reason):
            handleRefusal(of: changes, reason: reason)
        case .disconnected(let reason):
            report(.disconnected(reason: reason))
            connection.hasAnswered.send()
            numberOfLostConnections += 1
            retryLater(connection)
            return
        }
        if hasOperations, isReadyForOperations {
            Task {
                await catchUpAndRunOperations(.snapshot)
            }
        }
    }

    private func apply(_ snapshot: Snapshot, from connection: Connection) async {
        guard self.connection === connection, snapshot.generation > self.snapshot?.generation ?? .min else {
            return
        }
        var state = await SchedulerState.calculated(from: snapshot, subject: connection.backend.subject)
        // Another snapshot or user can have arrived in the meantime.
        guard self.connection === connection, snapshot.generation > self.snapshot?.generation ?? .min else {
            return
        }
        for resource in state.unsupported where !self.state.unsupported.contains(resource) {
            logger.error("\(resource.reference) isn't supported and is left as it is: \(resource.reason)")
        }
        for (definitions, revision) in registeredTasks.values {
            state.showCatalogTexts(of: definitions, in: revision, system: identifierSystem)
        }
        self.state = state
        self.snapshot = Snapshot(generation: snapshot.generation, isCaughtUp: snapshot.isCaughtUp, unconfirmed: snapshot.unconfirmed)
        connection.hasData.send()
        connection.hasAnswered.send()
        #if canImport(Darwin)
        reminders?.updateSoon()
        #endif
        backendIssues.removeAll { issue in
            if case .disconnected = issue { true } else { false }
        }
    }

    private func handleRefusal(of changes: [Change], reason: String) {
        guard let set = changes.lazy.compactMap(\.taskSet).first else {
            refusedCompletions.append((changes, reason))
            return
        }
        // Another device was faster. The rules decide again, with the current data.
        refusals[changes.map(\.fingerprint), default: 0] += 1
        guard !isBlocked(changes) else {
            report(.refused(changes, reason: reason))
            // Tasks that have moved from another scheduler can be missing now, so they have to go back.
            runImportsAgain()
            return
        }
        taskSetsToRunAgain.insert(set)
    }

    /// Tries again after a while, if something is still missing. The delay grows with every failure in a row.
    private func retryLater(_ connection: Connection) {
        guard self.connection === connection, retryTask == nil, snapshot == nil || hasOperations || hasLostConnection else {
            return
        }
        let delay = environment.retryDelay(numberOfFailures)
        numberOfFailures += 1
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else {
                return
            }
            retryTask = nil
            await refresh()
        }
    }

    private func stopRetrying() {
        retryTask?.cancel()
        retryTask = nil
        numberOfFailures = 0
        hasFailedToSave = false
    }

    private func report(_ issue: Issue) {
        guard !backendIssues.contains(issue) else {
            return
        }
        logger.error("\(String(describing: issue))")
        backendIssues.append(issue)
    }
}


// MARK: Registering tasks

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    private var hasLostConnection: Bool {
        numberOfLostConnections > numberOfRestoredConnections
    }

    private var hasOperations: Bool {
        !taskSetsToRunAgain.isEmpty || waitingOperations.contains { !blockedTaskSets.contains($0.set) }
    }

    /// The current date on this device.
    package var today: LocalDate {
        LocalDate(environment.now(), in: environment.timeZone())
    }

    /// Whether the stored versions are up to date, and the server has confirmed or refused all changes that this device has made to them.
    private var isReadyForOperations: Bool {
        guard let snapshot else {
            return false
        }
        return snapshot.isCaughtUp && !snapshot.unconfirmed.contains { $0.hasPrefix("ServiceRequest/") }
    }

    private func isReady(for operation: Operation) -> Bool {
        // An import only adds completions. It doesn't wait until the server has confirmed the tasks, so that the user never sees them without these.
        operation.isImport ? isCaughtUp : isReadyForOperations
    }

    /// Sets all tasks of a task set.
    ///
    /// - Important: Always pass the **complete** list. A task of the set that isn't in the list ends, also if you only wanted to add another one. An empty list
    ///     ends all of them.
    ///
    /// ```swift
    /// try await scheduler.setTasks([bloodPressure, weight], of: .main, revision: 1)
    ///
    /// // Adds a walk. The other two stay as they are.
    /// try await scheduler.setTasks([bloodPressure, weight, walk], of: .main, revision: 2)
    ///
    /// // Wrong: this ends the blood pressure and the weight.
    /// try await scheduler.setTasks([walk], of: .main, revision: 2)
    /// ```
    ///
    /// Call this whenever the app starts, also if nothing has changed. The scheduler stores new tasks, creates a new version of those that have changed, and
    /// ends those that are missing. All other tasks stay as they are, and what the user has done always stays. Changes apply from the beginning of the current day.
    ///
    /// Tasks of other sets aren't affected. To add single tasks at any time, for example those that a user creates, give each of them a set of its own.
    ///
    /// Before anything is written, the scheduler catches up with the server. If the server can't be reached, this returns
    /// ``TaskSetStatus/waiting``, and the tasks are registered as soon as it has caught up. A later call for the same set replaces one that is waiting.
    ///
    /// - Parameters:
    ///   - tasks: All tasks of the set, and not only the new ones.
    ///   - set: The name of the task set, which is ``TaskSet/main`` for most apps.
    ///   - revision: A number that the app increases whenever something in the set changes. The same number has to mean the same tasks on all
    ///     devices and platforms. Texts from a string catalog are the exception, see ``TaskDefinition/Text/init(localized:)``.
    ///   - run: How often the set has been started. It is 1, unless the set was ended with ``end(_:run:on:)`` and starts again.
    /// - Returns: Whether the changes were made. Problems with single tasks are in ``issues``, for example if a task has changed but the revision hasn't.
    /// - Throws: ``FHIRScheduler/InvalidTaskSet`` if the set or one of its tasks isn't valid, or an error if the tasks couldn't be stored on this device. The scheduler
    ///     then tries to store them again by itself.
    @discardableResult
    public func setTasks(_ tasks: [TaskDefinition], of set: TaskSet, revision: Int, run: Int = 1) async throws -> TaskSetStatus {
        try await setTasks(tasks, of: set, revision: revision, run: run, from: nil)
    }

    /// Has to be called before the tasks of a set are prepared, for example by reading files, if they are registered afterwards.
    ///
    /// - Returns: A number for ``endPreparing(_:of:)``.
    package func beginPreparing() -> Int {
        numberOfPreparations += 1
        return numberOfPreparations
    }

    /// Whether prepared tasks can still be registered. Call this right before, without waiting for anything else in between.
    ///
    /// - Parameters:
    ///   - preparation: The number from ``beginPreparing()``.
    ///   - set: The name of the task set.
    /// - Returns: `false` if the user has signed out since then, or if a call that began later has already registered or ended the set.
    package func endPreparing(_ preparation: Int, of set: TaskSet) -> Bool {
        let set = set.uri(in: identifierSystem)
        guard preparation > lastDiscardedPreparation, preparation > lastPreparations[set] ?? 0 else {
            return false
        }
        lastPreparations[set] = preparation
        return true
    }

    /// Reports what couldn't become a task of a set, instead of what was reported for this set before.
    ///
    /// - Parameters:
    ///   - tasks: What was left out, and why.
    ///   - set: The name of the task set.
    package func report(leftOut tasks: [(id: String, reason: String)], of set: TaskSet) {
        leftOutTasks[set.uri(in: identifierSystem)] = tasks.map { .taskLeftOut(id: $0.id, set: set, reason: $0.reason) }
    }

    /// Lets all calls that are still preparing the tasks of a set have no effect, if the app has registered or ended it without preparing anything.
    private func overtakePreparations(of set: String, by preparation: Int?) {
        if preparation == nil {
            lastPreparations[set] = numberOfPreparations
        }
    }

    /// Sets all tasks of a task set, and imports what another scheduler has recorded for them.
    ///
    /// - Parameters:
    ///   - endedRuns: Earlier runs of the set that end before that, the first one first.
    ///   - preparation: The number from ``beginPreparing()``, if the tasks were prepared and ``endPreparing(_:of:)`` has allowed to register them.
    ///   - earlierScheduler: The other scheduler, or `nil` if there is none. The import runs right after the tasks were registered, also if that
    ///     happens later.
    @discardableResult
    package func setTasks(
        _ tasks: [TaskDefinition],
        of set: TaskSet,
        revision: Int,
        run: Int,
        afterEnding endedRuns: [EndedRun] = [],
        preparation: Int? = nil,
        from earlierScheduler: (any EarlierScheduler)?
    ) async throws -> TaskSetStatus {
        let set = set.uri(in: identifierSystem)
        let revision = TaskSetRevision(set: set, run: run, revision: revision)
        try revision.validate(tasks, in: identifierSystem)
        overtakePreparations(of: set, by: preparation)
        cancelRegistrations(of: set)
        moveEnds(to: endedRuns, in: set)
        registeredTasks[set] = (tasks, revision)
        state.showCatalogTexts(of: tasks, in: revision, system: identifierSystem)
        #if canImport(Darwin)
        // If nothing has to be stored, there is no snapshot that would update them.
        reminders?.updateSoon()
        #endif
        var operations = endedRuns.map { Operation(set: set, kind: .end(run: $0.run, date: $0.date)) }
        operations.append(Operation(set: set, kind: .register(tasks, as: revision, from: earlierScheduler)))
        // An import that fails must not keep an app from registering its tasks without the other scheduler.
        cancelImports(for: set)
        if let earlierScheduler {
            operations.append(Operation(set: set, kind: .importCompletions(from: earlierScheduler)))
        }
        return try await schedule(operations)
    }

    /// Imports what another scheduler has recorded for tasks that are registered already.
    ///
    /// An import that is waiting or running already reads everything again before it ends, so this has no effect then.
    @discardableResult
    package func importCompletions(from earlierScheduler: any EarlierScheduler, for set: TaskSet) async throws -> TaskSetStatus {
        let set = set.uri(in: identifierSystem)
        guard !waitingOperations.contains(where: { $0.set == set && $0.isImport }) else {
            return .waiting
        }
        cancelImports(for: set)
        return try await schedule([Operation(set: set, kind: .importCompletions(from: earlierScheduler))])
    }

    /// Ends all tasks of a task set, for example when a participant leaves a study.
    ///
    /// Completions stay. To start the set again, call ``setTasks(_:of:revision:run:)`` with the next run.
    ///
    /// Every device that learns that a run was ended has to call this, also if the set has already been started again. It then ends the earlier runs
    /// first, beginning with the lowest one, because another device can have added tasks to them in the meantime.
    ///
    /// - Parameters:
    ///   - set: The name of the task set.
    ///   - run: The run that ends.
    ///   - date: The date on which the user stopped taking part. From this date on, the tasks don't apply any more.
    /// - Returns: Whether the changes were made.
    /// - Throws: ``FHIRScheduler/InvalidTaskSet`` if the set isn't valid, or an error if the changes couldn't be stored on this device. The scheduler then tries to
    ///     store them again by itself.
    @discardableResult
    public func end(_ set: TaskSet, run: Int, on date: LocalDate) async throws -> TaskSetStatus {
        try await end(set, runs: [EndedRun(run: run, date: date)])
    }

    /// Ends several runs of a task set, the first one first.
    ///
    /// - Parameters:
    ///   - set: The name of the task set.
    ///   - runs: The runs.
    ///   - preparation: The number from ``beginPreparing()``, if ``endPreparing(_:of:)`` has allowed this.
    @discardableResult
    package func end(_ set: TaskSet, runs: [EndedRun], preparation: Int? = nil) async throws -> TaskSetStatus {
        let set = set.uri(in: identifierSystem)
        for run in runs {
            try TaskSetRevision(set: set, run: run.run, revision: nil).validate([], in: identifierSystem)
        }
        overtakePreparations(of: set, by: preparation)
        if let run = registeredTasks[set]?.revision.run, runs.contains(where: { $0.run == run }) {
            // Nothing is imported for tasks that are over, also if they have been registered already. Nobody has to know what was left out any more either.
            cancelImports(for: set)
            leftOutTasks[set] = nil
        }
        for run in runs {
            cancelRegistrations(of: set, run: run.run)
        }
        moveEnds(to: runs, in: set)
        return try await schedule(runs.map { Operation(set: set, kind: .end(run: $0.run, date: $0.date)) })
    }

    /// - Parameter run: The run that ends, or `nil` if another registration replaces the ones of all runs.
    private func cancelRegistrations(of set: String, run: Int? = nil) {
        func isCancelled(_ operation: Operation) -> Bool {
            guard operation.set == set, case .register(_, let revision, _) = operation.kind else {
                return false
            }
            return run.map { $0 == revision.run } ?? true
        }
        cancelOperations(where: isCancelled)
    }

    /// Lets the earliest end of a run count, if another one is still waiting. The end of a version can't change once it is stored.
    ///
    /// The operations stay in their order, because a run has to end before the next one begins.
    private func moveEnds(to runs: [EndedRun], in set: String) {
        func moved(_ operation: Operation) -> Operation {
            guard operation.set == set, case let .end(run, date) = operation.kind,
                  let end = runs.first(where: { $0.run == run }), end.date < date else {
                return operation
            }
            var operation = operation
            operation.kind = .end(run: run, date: end.date)
            return operation
        }
        waitingOperations = waitingOperations.map(moved)
        finishedOperations = finishedOperations.map(moved)
    }

    /// A later import reads everything again, so it replaces an earlier one.
    private func cancelImports(for set: String) {
        cancelOperations { $0.set == set && $0.isImport }
    }

    /// Lets all imports run again. They leave out what is stored by now.
    ///
    /// This includes an import that is running, because it doesn't try the same completion twice.
    private func runImportsAgain() {
        taskSetsToRunAgain.formUnion((finishedOperations + waitingOperations).filter(\.isImport).map(\.set))
    }

    private func cancelOperations(where isCancelled: (Operation) -> Bool) {
        waitingOperations.removeAll(where: isCancelled)
        finishedOperations.removeAll(where: isCancelled)
    }

    /// Runs operations of one task set in their order, now or as soon as it is possible.
    private func schedule(_ operations: [Operation]) async throws -> TaskSetStatus {
        connectToInitialBackend()
        let ids = operations.map(\.id)
        waitingOperations += operations
        blockedTaskSets.subtract(operations.map(\.set))
        awaitedOperations.formUnion(ids)
        // The task is independent of the caller, so that a view that disappears doesn't cancel the registration.
        _ = await Task {
            await catchUpAndRunOperations(.operation)
        }.value
        awaitedOperations.subtract(ids)
        let finished = ids.map { results.removeValue(forKey: $0) }
        for result in finished {
            try result?.get()
        }
        // Operations that have finished can be waiting again by now, because another one of the set is about to run.
        guard finished.contains(where: { $0 == nil }) else {
            return .done
        }
        return waitingOperations.contains { ids.contains($0.id) } ? .waiting : .cancelled
    }

    /// Catches up with the server, and then runs the waiting operations. The ones that can't run yet keep waiting.
    ///
    /// - Returns: Whether the server could be reached.
    @discardableResult
    private func catchUpAndRunOperations(_ trigger: Trigger) async -> Bool {
        guard let connection else {
            return false
        }
        await connection.operationsLock.wait()
        defer {
            connection.operationsLock.signal()
        }
        guard self.connection === connection, trigger == .refresh || hasOperations, trigger != .snapshot || !hasFailedToSave else {
            return false
        }
        queueEarlierOperations()
        // An operation that is added from now on needs to catch up itself, because the server can have something new by then (R11).
        let operations = waitingOperations.map(\.id)
        let numberOfLostConnections = numberOfLostConnections
        do {
            await apply(try await connection.backend.catchUp(), from: connection)
            // The connection can have been lost again in the meantime, and the next user can already have another one.
            if self.connection === connection {
                numberOfRestoredConnections = numberOfLostConnections
            }
        } catch {
            logger.notice("The scheduler couldn't catch up: \(error)")
            retryLater(connection)
            return false
        }
        let isStored = await run(operations, with: connection)
        guard self.connection === connection else {
            return false
        }
        if isStored {
            stopRetrying()
            // The connection can have been lost while the operations were running.
            if hasLostConnection {
                retryLater(connection)
            }
        } else {
            hasFailedToSave = true
            retryLater(connection)
        }
        return true
    }

    /// Runs waiting operations, as long as nothing has to be confirmed by the server first.
    ///
    /// The operations of one set have to run in their order. A set that can't continue doesn't keep others from running.
    ///
    /// - Returns: `false` if changes couldn't be stored on this device.
    private func run(_ operations: [UUID], with connection: Connection) async -> Bool {
        var stoppedSets: Set<String> = []
        var isStored = true
        for id in operations {
            guard self.connection === connection else {
                break
            }
            guard let operation = waitingOperations.first(where: { $0.id == id }), !stoppedSets.contains(operation.set) else {
                continue
            }
            guard isReady(for: operation) else {
                stoppedSets.insert(operation.set)
                continue
            }
            do {
                switch try await perform(operation, with: connection) {
                case .complete:
                    finish(operation, with: .success(()))
                case .refused:
                    stoppedSets.insert(operation.set)
                case .blocked:
                    finish(operation, with: .success(()))
                    // The next run would end the old tasks with a wrong date, and that could never be corrected.
                    if case .end = operation.kind {
                        stoppedSets.insert(operation.set)
                        blockedTaskSets.insert(operation.set)
                    }
                }
            } catch {
                logger.error("The changes to the task set '\(operation.set)' couldn't be stored: \(error)")
                // An import only adds completions, so nothing depends on it.
                if !operation.isImport {
                    stoppedSets.insert(operation.set)
                }
                isStored = false
                finish(operation, with: .failure(error))
            }
        }
        return isStored
    }

    /// Tells the caller of an operation about its result. An operation that has failed keeps waiting.
    private func finish(_ operation: Operation, with result: Result<Void, any Error>) {
        // It can have been cancelled in the meantime, or the user has signed out.
        guard let index = waitingOperations.firstIndex(where: { $0.id == operation.id }) else {
            return
        }
        if awaitedOperations.contains(operation.id) {
            results[operation.id] = result
        }
        if case .success = result {
            finishedOperations.append(waitingOperations.remove(at: index))
        }
    }

    /// Lets the operations of a task set that have already run go first, if another one of the set is waiting or another device was faster.
    ///
    /// They change nothing if everything is still as they left it. If one of them was refused, it has to have its effect before a later one: the end of a
    /// run has its own date, and the next run would end the old tasks with another one.
    private func queueEarlierOperations() {
        let sets = taskSetsToRunAgain.union(waitingOperations.map(\.set))
        waitingOperations.insert(contentsOf: finishedOperations.filter { sets.contains($0.set) }, at: 0)
        finishedOperations.removeAll { sets.contains($0.set) }
        taskSetsToRunAgain = []
    }

    /// Makes the changes that an operation needs.
    private func perform(_ operation: Operation, with connection: Connection) async throws -> Outcome {
        if case .importCompletions(let earlierScheduler) = operation.kind {
            return try await importCompletions(from: earlierScheduler, for: operation.set, with: connection)
        }
        let plan = try plan(for: operation, with: connection)
        for issue in plan.issues where taskSetIssues[operation.set]?.contains(issue) != true {
            logger.error("\(String(describing: issue))")
        }
        taskSetIssues[operation.set] = plan.issues
        let units = plan.units.filter { !isBlocked($0) }
        for changes in units {
            await apply(try await connection.backend.save(changes), from: connection)
            guard self.connection === connection else {
                return .refused
            }
        }
        let remaining = units.isEmpty ? plan.units : try self.plan(for: operation, with: connection).units
        return remaining.isEmpty ? .complete : remaining.allSatisfy(isBlocked) ? .blocked : .refused
    }

    /// Stores the completions of another scheduler that aren't stored yet.
    ///
    /// The user can complete something there while this runs, so it looks again after storing until there is nothing new.
    private func importCompletions(
        from earlierScheduler: any EarlierScheduler,
        for set: String,
        with connection: Connection
    ) async throws -> Outcome {
        var attempted: Set<String> = []
        while true {
            let date = environment.now()
            let timeZone = environment.timeZone()
            let planner = CompletionImport(
                subject: connection.backend.subject,
                identifierSystem: identifierSystem,
                today: LocalDate(date, in: timeZone),
                now: try ExchangeInstant.fhirDateTime(date, offsetIn: timeZone)
            )
            let tasks = state.registeredTasks(system: identifierSystem, set: set)
            let completions = try earlierScheduler.completions(for: connection.backend.subject).filter { tasks.contains($0.task) }
            let missing = planner.resources(for: completions, in: state)
            let resources = missing.filter { attempted.insert($0.id?.value?.string ?? "").inserted }
            guard !resources.isEmpty else {
                // Something that the server has refused is still missing. The other scheduler has to keep it then.
                let isConfirmed = missing.isEmpty && isCaughtUp && pendingChanges.isEmpty
                try earlierScheduler.didImport(state.recordIDs, of: tasks, isConfirmed: isConfirmed)
                return .complete
            }
            // Servers limit how much can be stored at once.
            for start in stride(from: 0, to: resources.count, by: 100) {
                let changes = resources[start..<min(start + 100, resources.count)].map(Change.init(storing:))
                await apply(try await connection.backend.save(changes), from: connection)
                guard self.connection === connection else {
                    return .refused
                }
            }
        }
    }

    private func plan(for operation: Operation, with connection: Connection) throws -> RegistrationPlanner.Plan {
        let date = environment.now()
        let timeZone = environment.timeZone()
        let planner = RegistrationPlanner(
            subject: connection.backend.subject,
            identifierSystem: identifierSystem,
            today: LocalDate(date, in: timeZone),
            now: try ExchangeInstant.fhirDateTime(date, offsetIn: timeZone)
        )
        return switch operation.kind {
        case let .register(tasks, revision, earlierScheduler):
            planner.plan(registering: try adapt(tasks, of: operation.set, from: earlierScheduler, today: planner.today), as: revision, in: state)
        case let .end(run, date):
            planner.plan(ending: operation.set, run: run, on: date, in: state)
        case .importCompletions:
            RegistrationPlanner.Plan()
        }
    }

    /// Adds what the user already had to the tasks that aren't stored yet.
    private func adapt(
        _ tasks: [TaskDefinition],
        of set: String,
        from earlierScheduler: (any EarlierScheduler)?,
        today: LocalDate
    ) throws -> [TaskDefinition] {
        guard let earlierScheduler else {
            return tasks
        }
        let registered = state.registeredTasks(system: identifierSystem, set: set)
        return try tasks.map { registered.contains($0.id) ? $0 : try earlierScheduler.adapt($0, today: today) }
    }

    /// Whether the server has refused the same changes twice. The scheduler only tries again the next time the app starts.
    private func isBlocked(_ changes: [Change]) -> Bool {
        refusals[changes.map(\.fingerprint), default: 0] >= 2
    }
}


// MARK: Showing and completing tasks

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// The reason why an occurrence couldn't be completed, skipped or undone.
    public enum CompletionError: Error, Hashable, Sendable {
        /// The scheduler isn't connected to the data of a user, or the user has signed out in the meantime.
        case notConnected
        /// The task's ``TaskOccurrence/completionPolicy`` doesn't allow completing the occurrence now.
        case notAllowedNow
        /// The occurrence comes from the data of another user.
        case unknownOccurrence
    }

    /// The occurrences on a date, in the order of their times. Occurrences that take the whole day come first.
    ///
    /// A view that shows today has to pass the new date when the day or the time zone changes, for example when the app gets
    /// `NSCalendarDayChanged` or `NSSystemTimeZoneDidChange`.
    public func occurrences(on date: LocalDate) -> [TaskOccurrence] {
        occurrences(in: date...date)
    }

    /// The occurrences in a range of dates, in the order of their dates and times.
    public func occurrences(in dates: ClosedRange<LocalDate>) -> [TaskOccurrence] {
        state.occurrences(in: dates)
    }

    /// The occurrence with an id, or `nil` if the task doesn't have it any more.
    public func occurrence(_ id: TaskOccurrence.ID) -> TaskOccurrence? {
        state.occurrence(id)
    }

    /// Completes an occurrence.
    ///
    /// The completion counts right away, also if the device is offline. If the occurrence is already done, nothing is written, unless there is a
    /// new result.
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence.
    ///   - result: A reference to the result, such as the answers to a questionnaire. The scheduler stores the reference, but doesn't read, upload or
    ///     change the result.
    /// - Returns: The new completion, or the existing one if nothing was written.
    /// - Throws: ``CompletionError``, or an error if the completion couldn't be stored on this device.
    @discardableResult
    public func complete(_ occurrence: TaskOccurrence, result: Reference? = nil) async throws -> TaskOccurrence.Completion {
        let connection = try await beginChangingCompletions()
        defer {
            connection.completionsLock.signal()
        }
        let occurrence = try currentState(of: occurrence, for: connection)
        let date = environment.now()
        let timeZone = environment.timeZone()
        if let completion = occurrence.completions.first {
            // A second result is never lost, so it doesn't depend on the policy either.
            guard let result else {
                return completion
            }
            if let completion = occurrence.completions.first(where: { $0.results.contains { $0.isSameResult(as: result) } }) {
                return completion
            }
        } else if !occurrence.completionPolicy.allowsCompletion(of: occurrence, at: date, in: timeZone) {
            throw CompletionError.notAllowedNow
        }
        let completion = try TaskOccurrence.Completion(of: occurrence, by: connection.backend.subject, at: date, in: timeZone, result: result)
        await apply(try await connection.backend.save([.complete(completion.resource)]), from: connection)
        return completion
    }

    /// Undoes the completion of an occurrence. It is then open again, unless it was also skipped.
    ///
    /// What happens to the results is up to the app.
    ///
    /// - Parameter occurrence: The occurrence.
    /// - Returns: The references to the results that belonged to the completion.
    /// - Throws: ``CompletionError``, or an error if the change couldn't be stored on this device. If there are several completions, some of them can be
    ///     undone already. An app that needs their results should take them from ``TaskOccurrence/completions`` before it calls this.
    @discardableResult
    public func undoCompletion(of occurrence: TaskOccurrence) async throws -> [Reference] {
        try await undoCompletion(of: occurrence) { _ in true }
    }

    /// Undoes the completion of an occurrence, unless something about it has changed in the meantime.
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence.
    ///   - isStillWanted: Is called with the current state of the occurrence. If it returns `false`, nothing changes.
    @discardableResult
    package func undoCompletion(of occurrence: TaskOccurrence, if isStillWanted: (TaskOccurrence) -> Bool) async throws -> [Reference] {
        let connection = try await beginChangingCompletions()
        defer {
            connection.completionsLock.signal()
        }
        let occurrence = try currentState(of: occurrence, for: connection)
        guard isStillWanted(occurrence) else {
            return []
        }
        let completions = occurrence.completions
        for completion in completions {
            let writtenAt = completion.resource.authoredOn?.value?.pointInTime?.date ?? .distantPast
            try await undo(task: completion.id, writtenAt: writtenAt, with: connection)
        }
        return completions.flatMap(\.results)
    }

    /// Skips an occurrence that the user doesn't want to do, or can't do.
    ///
    /// The occurrence isn't open any more, and the user isn't reminded of it. Tasks that follow it are due as if the user had done it. They can still complete it
    /// afterwards.
    ///
    /// This counts right away, also if the device is offline. If the occurrence isn't open, nothing is written. It doesn't matter what the task's
    /// ``TaskOccurrence/completionPolicy`` is.
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence.
    ///   - reason: Why the user skips it. Use a code if the app has to understand it later, or shows it in the user's language.
    /// - Throws: ``CompletionError``, or an error if this couldn't be stored on this device.
    public func skip(_ occurrence: TaskOccurrence, reason: CodeableConcept? = nil) async throws {
        let connection = try await beginChangingCompletions()
        defer {
            connection.completionsLock.signal()
        }
        let occurrence = try currentState(of: occurrence, for: connection)
        // Unlike a completion, there is nothing to keep if the task doesn't have the occurrence any more.
        guard state.occurrence(occurrence.id)?.state == .open else {
            return
        }
        let change = try Change.skip(occurrence, by: connection.backend.subject, at: environment.now(), in: environment.timeZone(), reason: reason)
        await apply(try await connection.backend.save([change]), from: connection)
    }

    /// Takes back that an occurrence was skipped, also if a study excused the user from it. It is then open again, unless the user completed it.
    ///
    /// - Parameter occurrence: The occurrence.
    /// - Throws: ``CompletionError``, or an error if this couldn't be stored on this device.
    public func undoSkipping(_ occurrence: TaskOccurrence) async throws {
        let connection = try await beginChangingCompletions()
        defer {
            connection.completionsLock.signal()
        }
        for skip in try currentState(of: occurrence, for: connection).skips {
            try await undo(task: skip.id, writtenAt: skip.authoredOn.date, with: connection)
        }
    }

    /// Sets a `Task` to `entered-in-error`.
    private func undo(task id: String, writtenAt: Date, with connection: Connection) async throws {
        guard self.connection === connection else {
            throw CompletionError.notConnected
        }
        // FHIR doesn't allow a change before the resource was written, which the device's clock can claim.
        let date = max(environment.now(), writtenAt)
        let change = Change.undo(task: id, at: try ExchangeInstant.fhirDateTime(date, offsetIn: environment.timeZone()))
        await apply(try await connection.backend.save([change]), from: connection)
    }

    /// Waits until no other completion is changed, so that a double tap doesn't write two completions.
    ///
    /// - Returns: The connection. Its ``Connection/completionsLock`` has to be released afterwards.
    private func beginChangingCompletions() async throws -> Connection {
        guard let connection, isConnected else {
            throw CompletionError.notConnected
        }
        await connection.completionsLock.wait()
        guard self.connection === connection else {
            connection.completionsLock.signal()
            throw CompletionError.notConnected
        }
        return connection
    }

    /// The current state of an occurrence that the app passes in, which can be out of date.
    ///
    /// The completion still points to the version that the user saw. If the task doesn't have the occurrence any more, what the user did counts anyway.
    private func currentState(of occurrence: TaskOccurrence, for connection: Connection) throws -> TaskOccurrence {
        // A view can still show the data of the user before (B8).
        guard occurrence.subject.unicodeScalars.elementsEqual(connection.backend.subject.unicodeScalars) else {
            throw CompletionError.unknownOccurrence
        }
        return TaskOccurrence(seen: occurrence, current: state.occurrence(occurrence.id))
    }
}


// MARK: Helpers

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// What the scheduler gets from the device. Tests replace it.
    struct Environment: Sendable {
        var now: @Sendable () -> Date = { .now }
        var timeZone: @Sendable () -> TimeZone = { .current }
        /// How long to wait before trying again, after a number of failures in a row.
        var retryDelay: @Sendable (_ numberOfFailures: Int) -> Duration = { .seconds(5 * (1 << min($0, 6))) }
        /// How long a refresh waits for the app to connect the scheduler, and for the stored data.
        var connectionTimeout = Duration.seconds(10)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Reference {
    /// Whether this refers to the same result as another reference. One that has no `reference`, but an identifier, is compared as a whole.
    fileprivate func isSameResult(as other: Reference) -> Bool {
        if let address = reference?.value, address == other.reference?.value {
            true
        } else {
            self == other
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerState {
    /// Calculates the state outside of the main actor.
    @concurrent
    fileprivate static func calculated(from snapshot: FHIRScheduler.Snapshot, subject: String) async -> SchedulerState {
        SchedulerState(snapshot, subject: subject)
    }
}
