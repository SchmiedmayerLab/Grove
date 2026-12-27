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
public import class ModelsR4.Reference
public import Observation


/// Schedules tasks that the user should do, and records when they were done.
///
/// ```swift
/// let scheduler = FHIRScheduler(identifierSystem: "https://example.org/my-app/tasks", backend: OnDeviceSchedulerBackend())
///
/// try await scheduler.register(
///     [TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .weekly(on: .monday, at: "09:00"))],
///     as: "https://example.org/my-app/task-sets/main",
///     revision: 1
/// )
///
/// for occurrence in scheduler.occurrences(on: LocalDate(.now)) {
///     print(occurrence.title.localized(), occurrence.state)
/// }
/// ```
///
/// The scheduler shows the data of one user at a time. All of it is stored by a ``SchedulerBackend`` as FHIR resources. SwiftUI views that call
/// ``occurrences(on:)`` update when something changes, also if the change comes from another device.
///
/// ## Topics
///
/// ### Connecting
/// - ``init(identifierSystem:backend:)``
/// - ``connect(to:)``
/// - ``disconnect()``
/// - ``isConnected``
/// - ``isCaughtUp``
/// - ``pendingChanges``
/// - ``refresh()``
///
/// ### Registering tasks
/// - ``register(_:as:revision:run:)``
/// - ``end(_:run:on:)``
///
/// ### Showing and completing tasks
/// - ``occurrences(on:)``
/// - ``occurrences(in:)``
/// - ``occurrence(_:)``
/// - ``complete(_:result:)``
/// - ``undoCompletion(of:)``
///
/// ### Problems
/// - ``issues``
@available(iOS 18, macOS 15, watchOS 11, *)
@Observable
@MainActor
public final class FHIRScheduler: Module, EnvironmentAccessible {
    /// What happened to a call that registers or ends a task set.
    public enum TaskSetStatus: Hashable, Sendable {
        /// The changes were made.
        case done
        /// The server can't be reached, or no user is signed in. The scheduler makes the changes as soon as it is connected and has caught up.
        case waiting
    }

    private struct Connection {
        let id = UUID()
        let backend: any SchedulerBackend
        let updates: AsyncStream<SchedulerBackendUpdate>
    }

    /// Something that the app wants to do with a task set.
    private enum Operation {
        case register([TaskDefinition], as: TaskSetRevision)
        case end(set: String, run: Int, date: LocalDate)

        var set: String {
            switch self {
            case .register(_, let revision): revision.set
            case .end(let set, _, _): set
            }
        }
    }

    /// The system of the identifiers of all tasks that are registered with this scheduler.
    public let identifierSystem: String

    private var state = SchedulerState()
    /// The latest snapshot without its resources.
    private var snapshot: SchedulerSnapshot?
    private var taskSetIssues: [String: [SchedulerIssue]] = [:]
    private var backendIssues: [SchedulerIssue] = []

    @ObservationIgnored private let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "FHIRScheduler")
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let timeZone: @Sendable () -> TimeZone
    /// The backend to connect to when Grove configures the module.
    @ObservationIgnored private var initialBackend: (any SchedulerBackend)?
    @ObservationIgnored private var connection: Connection?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    /// Operations that wait for the server, in the order in which they have to run.
    @ObservationIgnored private var waitingOperations: [(id: UUID, operation: Operation)] = []
    /// Operations that have run. They run again if another device was faster.
    @ObservationIgnored private var finishedOperations: [(id: UUID, operation: Operation)] = []
    /// The task sets for which another device was faster. Their operations have to run again.
    @ObservationIgnored private var taskSetsToRunAgain: Set<String> = []
    /// How often the same changes to versions were refused.
    @ObservationIgnored private var refusals: [[String]: Int] = [:]
    /// Refused changes to completions, until the next snapshot shows what is really stored.
    @ObservationIgnored private var refusedCompletions: [(changes: [SchedulerChange], reason: String)] = []
    @ObservationIgnored private let operationsLock = AsyncSemaphore()
    @ObservationIgnored private let completionsLock = AsyncSemaphore()

    /// Whether the scheduler is connected to the data of a user.
    public var isConnected: Bool {
        snapshot != nil
    }

    /// Whether everything that the server had when the scheduler connected has arrived on this device.
    ///
    /// Until then, tasks and completions can be missing, for example after the app was reinstalled.
    public var isCaughtUp: Bool {
        snapshot?.isCaughtUp ?? false
    }

    /// The resources with changes that the server hasn't confirmed yet, such as `Task/1234`.
    public var pendingChanges: Set<String> {
        snapshot?.unconfirmed ?? []
    }

    /// Everything that the app should know about, such as resources that aren't supported.
    public var issues: [SchedulerIssue] {
        state.unsupported.map { .unsupported($0) } + taskSetIssues.sorted { $0.key < $1.key }.flatMap(\.value) + backendIssues
    }

    /// Creates a scheduler.
    ///
    /// - Parameters:
    ///   - identifierSystem: The URL of the app's task identifiers, such as `https://example.org/my-app/tasks`. It has to be the same on all
    ///     platforms, and must never change.
    ///   - backend: The backend to connect to. An app with accounts leaves it out, and calls ``connect(to:)`` when the user signs in.
    public convenience init(identifierSystem: String, backend: (any SchedulerBackend)? = nil) {
        self.init(identifierSystem: identifierSystem, backend: backend, now: { .now }, timeZone: { .current })
    }

    init(
        identifierSystem: String,
        backend: (any SchedulerBackend)? = nil,
        now: @escaping @Sendable () -> Date,
        timeZone: @escaping @Sendable () -> TimeZone
    ) {
        precondition(
            TaskIdentifier.isValid(identifierSystem) && identifierSystem.isCanonicalURI,
            "'\(identifierSystem)' can't be the system of task identifiers. It has to be a URL without spaces and special characters."
        )
        self.identifierSystem = identifierSystem
        self.initialBackend = backend
        self.now = now
        self.timeZone = timeZone
    }

    @_documentation(visibility: internal)
    public func configure() {
        connectToInitialBackend()
    }
}


// MARK: Connecting

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// Connects to the data of a user, for example when they sign in.
    ///
    /// - Parameter backend: The backend that stores the user's data.
    public func connect(to backend: any SchedulerBackend) {
        if connection != nil {
            disconnect()
        }
        initialBackend = nil
        let connection = Connection(backend: backend, updates: backend.updates())
        self.connection = connection
        updatesTask = Task { [weak self] in
            for await update in connection.updates {
                guard let self else {
                    return
                }
                await self.handle(update, from: connection)
            }
        }
    }

    /// Disconnects from the data of the user, for example when they sign out. This removes it from memory, and deletes nothing.
    ///
    /// Task sets that were registered for this user are forgotten. Register them again for the next one.
    public func disconnect() {
        updatesTask?.cancel()
        updatesTask = nil
        connection = nil
        snapshot = nil
        state = SchedulerState()
        taskSetIssues = [:]
        backendIssues = []
        waitingOperations = []
        finishedOperations = []
        taskSetsToRunAgain = []
        refusals = [:]
        refusedCompletions = []
    }

    /// Asks the server for everything that it has now.
    ///
    /// Call this whenever the system wakes up the app in the background, so that the device learns what the user did on other devices.
    ///
    /// - Returns: Whether the server could be reached.
    @discardableResult
    public func refresh() async -> Bool {
        connectToInitialBackend()
        guard let connection else {
            return false
        }
        do {
            await apply(try await connection.backend.catchUp(), from: connection)
        } catch {
            logger.notice("The scheduler couldn't catch up: \(error)")
            return false
        }
        await runWaitingOperations()
        return true
    }

    private func connectToInitialBackend() {
        if let backend = initialBackend, connection == nil {
            connect(to: backend)
        }
    }

    private func handle(_ update: SchedulerBackendUpdate, from connection: Connection) async {
        guard self.connection?.id == connection.id else {
            return
        }
        switch update {
        case .snapshot(let snapshot):
            await apply(snapshot, from: connection)
            for refusal in refusedCompletions where !refusal.changes.allSatisfy({ $0.isStored(in: snapshot) }) {
                report(.refused(refusal.changes, reason: refusal.reason))
            }
            refusedCompletions = []
        case let .problem(.refused(changes, reason)):
            handleRefusal(of: changes, reason: reason)
        case .problem(.disconnected(let reason)):
            report(.disconnected(reason: reason))
        }
        if hasOperations, isReadyForOperations {
            Task {
                await runWaitingOperations()
            }
        }
    }

    private func apply(_ snapshot: SchedulerSnapshot, from connection: Connection) async {
        guard snapshot.number > self.snapshot?.number ?? .min else {
            return
        }
        let state = await SchedulerState.calculated(from: snapshot)
        // Another snapshot or user can have arrived in the meantime.
        guard self.connection?.id == connection.id, snapshot.number > self.snapshot?.number ?? .min else {
            return
        }
        for resource in state.unsupported where !self.state.unsupported.contains(resource) {
            logger.error("\(resource.reference) isn't supported and is left as it is: \(resource.reason)")
        }
        self.state = state
        self.snapshot = SchedulerSnapshot(number: snapshot.number, isCaughtUp: snapshot.isCaughtUp, unconfirmed: snapshot.unconfirmed)
    }

    private func handleRefusal(of changes: [SchedulerChange], reason: String) {
        guard let set = changes.lazy.compactMap(\.taskSet).first else {
            refusedCompletions.append((changes, reason))
            return
        }
        // Another device was faster. The rules decide again, with the current data.
        refusals[changes.map(\.fingerprint), default: 0] += 1
        guard !isBlocked(changes) else {
            report(.refused(changes, reason: reason))
            return
        }
        taskSetsToRunAgain.insert(set)
    }

    private func report(_ issue: SchedulerIssue) {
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
    private var hasOperations: Bool {
        !waitingOperations.isEmpty || !taskSetsToRunAgain.isEmpty
    }

    /// Whether the stored versions are up to date, and the server has confirmed or refused all changes that this device has made to them.
    private var isReadyForOperations: Bool {
        guard let snapshot else {
            return false
        }
        return snapshot.isCaughtUp && !snapshot.unconfirmed.contains { $0.hasPrefix("ServiceRequest/") }
    }

    /// Registers all tasks of a task set.
    ///
    /// An app registers its complete task set whenever it starts. The scheduler stores new tasks, creates a new version of tasks that have changed,
    /// and ends tasks that aren't part of the set any more. Changes apply from the beginning of the current day.
    ///
    /// Before anything is written, the scheduler catches up with the server. If the server can't be reached, this returns
    /// ``TaskSetStatus/waiting``, and the tasks are registered as soon as it has caught up.
    ///
    /// - Parameters:
    ///   - tasks: All tasks of the set.
    ///   - set: The URI of the task set, such as `https://example.org/my-app/task-sets/main`.
    ///   - revision: A number that the app increases whenever something in the set changes. The same number has to mean the same tasks on all
    ///     devices and platforms.
    ///   - run: How often the set has been started. It is 1, unless the set was ended with ``end(_:run:on:)`` and starts again.
    /// - Throws: ``InvalidTaskSet`` if the set or one of its tasks isn't valid, or an error if the tasks couldn't be stored on this device.
    @discardableResult
    public func register(_ tasks: [TaskDefinition], as set: String, revision: Int, run: Int = 1) async throws -> TaskSetStatus {
        try TaskSetRevision(set: set, run: run, revision: revision).validate()
        var ids: Set<String> = []
        for task in tasks {
            try task.validate()
            guard ids.insert(task.id).inserted else {
                throw InvalidTaskSet.task(id: task.id, reason: "Another task in the set has the same id.")
            }
        }
        cancelRegistrations(of: set)
        return try await schedule(.register(tasks, as: TaskSetRevision(set: set, run: run, revision: revision)))
    }

    /// Ends all tasks of a task set, for example when a participant leaves a study.
    ///
    /// Completions stay. To start the set again, call ``register(_:as:revision:run:)`` with the next run.
    ///
    /// Every device that learns that a run was ended has to call this, also if the set has already been started again. It then ends the earlier runs
    /// first, beginning with the lowest one, because another device can have added tasks to them in the meantime.
    ///
    /// - Parameters:
    ///   - set: The URI of the task set.
    ///   - run: The run that ends.
    ///   - date: The date on which the user stopped taking part. From this date on, the tasks don't apply any more.
    /// - Throws: ``InvalidTaskSet`` if the set isn't valid, or an error if the changes couldn't be stored on this device.
    @discardableResult
    public func end(_ set: String, run: Int, on date: LocalDate) async throws -> TaskSetStatus {
        try TaskSetRevision(set: set, run: run, revision: nil).validate()
        cancelRegistrations(of: set, run: run)
        return try await schedule(.end(set: set, run: run, date: date))
    }

    private func cancelRegistrations(of set: String, run: Int? = nil) {
        func isCancelled(_ entry: (id: UUID, operation: Operation)) -> Bool {
            guard case .register(_, let revision) = entry.operation else {
                return false
            }
            return revision.set == set && run.map { $0 == revision.run } ?? true
        }
        waitingOperations.removeAll(where: isCancelled)
        finishedOperations.removeAll(where: isCancelled)
    }

    private func schedule(_ operation: Operation) async throws -> TaskSetStatus {
        connectToInitialBackend()
        let id = UUID()
        waitingOperations.append((id, operation))
        // The task is independent of the caller, so that a view that disappears doesn't cancel the registration.
        let error = await Task {
            await runWaitingOperations()
        }.value
        guard waitingOperations.contains(where: { $0.id == id }) else {
            return .done
        }
        if let error {
            throw error
        }
        return .waiting
    }

    /// Runs the waiting operations. The ones that can't run yet keep waiting until the backend sends a snapshot.
    ///
    /// - Returns: The error if changes couldn't be stored on this device.
    @discardableResult
    private func runWaitingOperations() async -> (any Error)? {
        await operationsLock.wait()
        defer {
            operationsLock.signal()
        }
        guard let connection, hasOperations else {
            return nil
        }
        do {
            await apply(try await connection.backend.catchUp(), from: connection)
        } catch {
            logger.notice("Task sets are registered later, because the scheduler couldn't catch up: \(error)")
            return nil
        }
        while self.connection?.id == connection.id, isReadyForOperations {
            waitingOperations.insert(contentsOf: finishedOperations.filter { taskSetsToRunAgain.contains($0.operation.set) }, at: 0)
            finishedOperations.removeAll { taskSetsToRunAgain.contains($0.operation.set) }
            taskSetsToRunAgain = []
            guard let entry = waitingOperations.first else {
                break
            }
            do {
                try await perform(entry.operation, with: connection)
            } catch {
                logger.error("The changes to the task set '\(entry.operation.set)' couldn't be stored: \(error)")
                return error
            }
            // It can have been cancelled in the meantime.
            if let index = waitingOperations.firstIndex(where: { $0.id == entry.id }) {
                finishedOperations.append(waitingOperations.remove(at: index))
            }
        }
        return nil
    }

    private func perform(_ operation: Operation, with connection: Connection) async throws {
        let date = now()
        let timeZone = timeZone()
        let planner = RegistrationPlanner(
            subject: connection.backend.subject,
            identifierSystem: identifierSystem,
            today: LocalDate(date, in: timeZone),
            now: try ExchangeInstant.fhirDateTime(date, offsetIn: timeZone)
        )
        let plan = switch operation {
        case let .register(tasks, revision):
            planner.plan(registering: tasks, as: revision, in: state)
        case let .end(set, run, date):
            planner.plan(ending: set, run: run, on: date, in: state)
        }
        for issue in plan.issues where taskSetIssues[operation.set]?.contains(issue) != true {
            logger.error("\(String(describing: issue))")
        }
        taskSetIssues[operation.set] = plan.issues
        for changes in plan.units where !isBlocked(changes) {
            await apply(try await connection.backend.save(changes), from: connection)
            guard self.connection?.id == connection.id else {
                return
            }
        }
    }

    /// Whether the server has refused the same changes twice. The scheduler only tries again the next time the app starts.
    private func isBlocked(_ changes: [SchedulerChange]) -> Bool {
        refusals[changes.map(\.fingerprint), default: 0] >= 2
    }
}


// MARK: Showing and completing tasks

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// The reason why an occurrence couldn't be completed or undone.
    public enum CompletionError: Error, Hashable, Sendable {
        /// The scheduler isn't connected to the data of a user.
        case notConnected
        /// The task's ``TaskOccurrence/completionPolicy`` doesn't allow completing the occurrence now.
        case notAllowedNow
    }

    /// The occurrences on a date, in the order of their times. Occurrences that take the whole day come first.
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
    public func complete(_ occurrence: TaskOccurrence, result: Reference? = nil) async throws -> TaskCompletion {
        // One after the other, so that a double tap doesn't write two completions.
        await completionsLock.wait()
        defer {
            completionsLock.signal()
        }
        guard let connection else {
            throw CompletionError.notConnected
        }
        let occurrence = state.occurrence(occurrence.id) ?? occurrence
        let date = now()
        let timeZone = timeZone()
        if let completion = occurrence.completions.first {
            // A second result is never lost, so it doesn't depend on the policy either.
            guard let result else {
                return completion
            }
            if let completion = occurrence.completions.first(where: { $0.results.contains { $0.reference == result.reference } }) {
                return completion
            }
        } else if !occurrence.completionPolicy.allowsCompletion(of: occurrence, at: date, in: timeZone) {
            throw CompletionError.notAllowedNow
        }
        let completion = try TaskCompletion(of: occurrence, by: connection.backend.subject, at: date, in: timeZone, result: result)
        await apply(try await connection.backend.save([.complete(completion.resource)]), from: connection)
        return completion
    }

    /// Undoes the completion of an occurrence, which is then open again.
    ///
    /// What happens to the results is up to the app.
    ///
    /// - Parameter occurrence: The occurrence.
    /// - Returns: The references to the results that belonged to the completion.
    /// - Throws: ``CompletionError``, or an error if the change couldn't be stored on this device.
    @discardableResult
    public func undoCompletion(of occurrence: TaskOccurrence) async throws -> [Reference] {
        await completionsLock.wait()
        defer {
            completionsLock.signal()
        }
        guard let connection else {
            throw CompletionError.notConnected
        }
        let completions = state.occurrence(occurrence.id)?.completions ?? []
        let timeZone = timeZone()
        for completion in completions {
            // FHIR doesn't allow a change before the resource was written, which the device's clock can claim.
            let date = max(now(), completion.resource.authoredOn?.value?.pointInTime ?? .distantPast)
            let change = SchedulerChange.undo(task: completion.id, at: try ExchangeInstant.fhirDateTime(date, offsetIn: timeZone))
            await apply(try await connection.backend.save([change]), from: connection)
        }
        return completions.flatMap(\.results)
    }
}


// MARK: Helpers

@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerState {
    /// Calculates the state outside of the main actor.
    @concurrent
    fileprivate static func calculated(from snapshot: SchedulerSnapshot) async -> SchedulerState {
        SchedulerState(snapshot)
    }
}
