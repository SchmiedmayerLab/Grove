//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
public import Grove
public import GroveFHIRScheduler
@_spi(APISupport) public import GroveScheduler
public import ModelsR4
import OSLog
import SwiftData


/// Moves the tasks of an app from `GroveScheduler` to `GroveFHIRScheduler`, together with what the user has already done.
///
/// ```swift
/// @Environment(SchedulerMigration.self) private var migration
///
/// try await migration.register(
///     [TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .weekly(on: .monday, at: "09:00"))],
///     as: "https://example.org/my-app/task-sets/main",
///     revision: 1,
///     renamed: ["blood-pressure": "bp"]
/// )
/// ```
///
/// Afterwards, the tasks and their completions are in the `FHIRScheduler`. The old `Scheduler` keeps its data, but doesn't show the tasks any more and
/// doesn't remind about them.
///
/// ## Topics
///
/// ### Creating the module
/// - ``init()``
/// - ``init(skipReason:)``
///
/// ### Moving tasks
/// - ``register(_:as:revision:run:renamed:)``
///
/// ### Data that stays in the old scheduler
/// - ``unimportedOutcomes()``
/// - ``deleteEarlierData()``
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
public final class SchedulerMigration: Module, EnvironmentAccessible, DefaultInitializable {
    @Dependency(Scheduler.self) private var earlierScheduler
    @Dependency(FHIRScheduler.self) package var scheduler

    private let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "SchedulerMigration")
    /// The task sets that were registered since the app started.
    private var movingTasks: [String: MovingTasks] = [:]
    // periphery:ignore - holding it keeps the subscription alive
    private var outcomeSubscription: AnyObject?

    private let skipReason: @MainActor (Outcome) -> CodeableConcept?

    nonisolated public init() {
        self.skipReason = { _ in nil }
    }

    /// Creates the module for an app that lets the user skip tasks in the old scheduler.
    ///
    /// - Parameter skipReason: Returns why the user skipped a task, or `nil` if they did it. The old scheduler doesn't know the difference, so an app has to store it
    ///     with the outcome.
    nonisolated public init(skipReason: @escaping @MainActor (Outcome) -> CodeableConcept?) {
        self.skipReason = skipReason
    }

    @_documentation(visibility: internal)
    public func configure() {
        // The old scheduler doesn't know whose data it contains, so this has to notice when someone else signs in.
        scheduler.didConnect = { [weak self] user in
            self?.userDidSignIn(user)
        }
        if let user = scheduler.user {
            userDidSignIn(user)
        }
        // A screen that was open while its task moved can still complete it in the old scheduler.
        outcomeSubscription = earlierScheduler.observeNewOutcomes { [weak self] outcome in
            guard let self, earlierScheduler.movedTasks.contains(outcome.task.id) else {
                return
            }
            for (set, movingTasks) in movingTasks where movingTasks.newIDs[outcome.task.id] != nil {
                Swift::Task { [weak self] in
                    await self?.importCompletions(for: set)
                }
            }
        }
    }

    private func importCompletions(for set: String) async {
        // The app can have registered the set again since the import was requested.
        guard let movingTasks = movingTasks[set] else {
            return
        }
        do {
            try await scheduler.importCompletions(from: movingTasks, for: set)
        } catch {
            logger.error("A completion couldn't be imported. It is imported the next time the app starts: \(error)")
        }
    }

    private func userDidSignIn(_ user: String) {
        do {
            try earlierScheduler.userDidSignIn(user)
        } catch {
            // Nothing moves until this works, because the first step of every move does it again.
            logger.error("The user couldn't be recorded: \(error)")
        }
    }

    /// Registers all tasks of a task set, and moves those that the old scheduler has.
    ///
    /// Call this instead of `FHIRScheduler.register(_:as:revision:run:)` whenever the app starts, as long as there can be users whose data hasn't moved. It does
    /// the same for tasks that the old scheduler doesn't have.
    ///
    /// A task moves if the old scheduler has a task with the same id, or with one of the ids in `renamed`:
    ///
    /// - Its outcomes become completions, for the occurrence on the same date with the nearest time.
    /// - Missed occurrences go back to the last date on which the old and the new schedule differ. A task that is due once stays visible until the user does
    ///   it. Whether they still can depends on the completion policy: `.sameDay` only allows the day itself here, although it always allowed other days in
    ///   the old scheduler.
    /// - If its definition has no start date, it counts from the start date in the old scheduler.
    ///
    /// If the server can't be reached, this returns `TaskSetStatus.waiting`, and the tasks stay in the old scheduler until it can.
    ///
    /// The old scheduler doesn't know whose data it contains. What it contains when `FHIRScheduler.connect(to:)` is called for the first time belongs to that
    /// user. When someone else signs in later, only what is recorded from then on belongs to them. The first user still gets the rest when they come back.
    ///
    /// - Parameters:
    ///   - tasks: All tasks of the set, also those that have moved before.
    ///   - set: The URI of the task set.
    ///   - revision: A number that the app increases whenever something in the set changes, also if another task moves.
    ///   - run: How often the set has been started.
    ///   - renamed: The ids of tasks in the old scheduler that are called differently now, and their new ids.
    /// - Returns: Whether the tasks were registered and everything was imported.
    /// - Throws: `FHIRScheduler.InvalidTaskSet` if the set or one of its tasks isn't valid, or an error if the old data couldn't be read or the new data couldn't be stored.
    ///     Nothing is lost then, and the scheduler tries again by itself. If the old data can never be read again, register the tasks with
    ///     `FHIRScheduler.register(_:as:revision:run:)` instead.
    @discardableResult
    public func register(
        _ tasks: [TaskDefinition],
        as set: String,
        revision: Int,
        run: Int = 1,
        renamed: [String: String] = [:]
    ) async throws -> FHIRScheduler.TaskSetStatus {
        try await register(tasks, as: set, revision: revision, run: run, renamed: renamed, afterEnding: [], preparation: nil, since: nil)
    }

    /// Registers all tasks of a task set, and moves those that the old scheduler has, but not everything that is in there.
    ///
    /// - Parameters:
    ///   - endedRuns: Earlier runs of the set that end before that, the first one first.
    ///   - preparation: The number from `FHIRScheduler.beginPreparing()`, if the tasks were prepared.
    ///   - earliestDate: The first date that the tasks are about. What the user did before stays in the old scheduler, and tasks that were due once before that
    ///       don't come back.
    package func register( // swiftlint:disable:this function_parameter_count
        _ tasks: [TaskDefinition],
        as set: String,
        revision: Int,
        run: Int,
        renamed: [String: String],
        afterEnding endedRuns: [FHIRScheduler.EndedRun],
        preparation: Int?,
        since earliestDate: LocalDate?
    ) async throws -> FHIRScheduler.TaskSetStatus {
        let ids = Set(tasks.map(\.id))
        if let missing = renamed.values.sorted().first(where: { !ids.contains($0) }) {
            throw FHIRScheduler.InvalidTaskSet.task(id: missing, reason: "An old task should move to it, but it isn't part of the set.")
        }
        // An old id that is listed belongs to the task it was renamed to, also if a new task uses the same id.
        let newIDs = Dictionary(uniqueKeysWithValues: ids.map { ($0, $0) }).merging(renamed) { $1 }
        try FHIRScheduler.TaskSetRevision(set: set, run: run, revision: revision).validate(tasks)
        let tasksOfThePast = tasks.filter { $0.isOver(before: earliestDate) }.map(\.id)
        let movingTasks = MovingTasks(
            scheduler: earlierScheduler,
            newIDs: newIDs,
            triggers: Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.triggers) }).filter { !$0.value.isEmpty },
            earliestDate: earliestDate,
            tasksOfThePast: tasksOfThePast,
            skipReason: skipReason
        )
        self.movingTasks[set] = movingTasks
        return try await scheduler.register(
            tasks,
            as: set,
            revision: revision,
            run: run,
            afterEnding: endedRuns,
            preparation: preparation,
            from: movingTasks
        )
    }

    /// The outcomes in the old scheduler that belong to the user who is signed in, but aren't in the new one.
    ///
    /// These are the outcomes of tasks that haven't moved, for example because the app doesn't have them any more. If nobody is signed in, these are the
    /// outcomes of all users, so call this before `FHIRScheduler.disconnect()`. As long as `FHIRScheduler.isConnected` is `false`, it isn't known which outcomes
    /// were imported, so these are all of the user's.
    public func unimportedOutcomes() throws -> [Outcome] {
        let user = scheduler.user
        if let user {
            try earlierScheduler.userDidSignIn(user)
        }
        let imported = scheduler.recordIDs
        return try earlierScheduler.context.fetch(FetchDescriptor<Outcome>()).filter { outcome in
            !imported.contains(outcome.completionID) && user.map { earlierScheduler.isOutcome(outcome, of: $0) } ?? true
        }
    }

    /// Deletes what the user who is signed in has done in the old scheduler, for example when they sign out.
    ///
    /// This also deletes the old tasks, unless outcomes of another user are left, which need them. If nobody is signed in, it deletes the data of all users.
    /// Tasks that have moved stay in the new scheduler, also for the next user.
    ///
    /// If the data stays, nobody else gets it in the new scheduler, but it is still on the device. Before you call this, check whether there are
    /// ``unimportedOutcomes()`` or changes that the server doesn't have yet, which `FHIRScheduler.pendingChanges` contains. They would be lost.
    public func deleteEarlierData() throws {
        try earlierScheduler.deleteData(of: scheduler.user)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// The ids of the tasks that this one follows, with the numbers of days since.
    fileprivate var triggers: [String: Int] {
        if case .after(let triggers) = schedule.start {
            Dictionary(triggers.map { ($0.task, $0.days) }) { first, _ in first }
        } else {
            [:]
        }
    }

    /// Whether the task was due once, before the first date that the tasks of its set are about.
    fileprivate func isOver(before earliestDate: LocalDate?) -> Bool {
        if let earliestDate, schedule.rhythm == .once, case .on(let date) = schedule.start {
            date < earliestDate
        } else {
            false
        }
    }
}
#endif
