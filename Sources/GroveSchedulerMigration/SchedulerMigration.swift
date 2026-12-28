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
/// ### Moving tasks
/// - ``register(_:as:revision:run:renamed:)``
///
/// ### Data that stays behind
/// - ``unimportedOutcomes()``
/// - ``deleteEarlierData()``
@available(iOS 18, macOS 15, watchOS 11, *)
@MainActor
public final class SchedulerMigration: Module, EnvironmentAccessible, DefaultInitializable {
    @Dependency(Scheduler.self) private var earlierScheduler
    @Dependency(FHIRScheduler.self) private var scheduler

    private let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "SchedulerMigration")
    /// The task sets that were registered since the app started.
    private var movingTasks: [String: MovingTasks] = [:]
    // periphery:ignore - holding it keeps the subscription alive
    private var outcomeSubscription: AnyObject?

    nonisolated public init() {}

    @_documentation(visibility: internal)
    public func configure() {
        // A screen that was open while its task moved can still complete it in the old scheduler.
        outcomeSubscription = earlierScheduler.observeNewOutcomes { [weak self] outcome in
            guard let self, earlierScheduler.movedTasks.ids.contains(outcome.task.id) else {
                return
            }
            for (set, movingTasks) in movingTasks where movingTasks.newIDs[outcome.task.id] != nil {
                Swift::Task { [scheduler, logger] in
                    do {
                        try await scheduler.importCompletions(from: movingTasks, for: set)
                    } catch {
                        logger.error("A completion couldn't be imported. It is imported the next time the app starts: \(error)")
                    }
                }
            }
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
    /// - Missed occurrences go back to the last date on which the old and the new schedule differ. A task that is due once stays open.
    /// - If its definition has no start date, it counts from the start date in the old scheduler.
    ///
    /// If the server can't be reached, this returns `TaskSetStatus.waiting`, and the tasks stay in the old scheduler until it can.
    ///
    /// The old scheduler doesn't know whose data it contains. The data moves to the first user who is signed in when this is called, and never to another
    /// one.
    ///
    /// - Parameters:
    ///   - tasks: All tasks of the set, also those that have moved before.
    ///   - set: The URI of the task set.
    ///   - revision: A number that the app increases whenever something in the set changes, also if another task moves.
    ///   - run: How often the set has been started.
    ///   - renamed: The ids of tasks in the old scheduler that are called differently now, and their new ids.
    /// - Returns: Whether the tasks were registered and everything was imported.
    /// - Throws: `InvalidTaskSet` if the set or one of its tasks isn't valid, or an error if the old data couldn't be read or the new data couldn't be stored.
    ///     Nothing is lost then, and the scheduler tries again by itself.
    @discardableResult
    public func register(
        _ tasks: [TaskDefinition],
        as set: String,
        revision: Int,
        run: Int = 1,
        renamed: [String: String] = [:]
    ) async throws -> FHIRScheduler.TaskSetStatus {
        let ids = Set(tasks.map(\.id))
        if let missing = renamed.values.sorted().first(where: { !ids.contains($0) }) {
            throw InvalidTaskSet.task(id: missing, reason: "An old task should move to it, but it isn't part of the set.")
        }
        // An old id that is listed belongs to the task it was renamed to, also if a new task uses the same id.
        let newIDs = Dictionary(uniqueKeysWithValues: ids.map { ($0, $0) }).merging(renamed) { $1 }
        let movingTasks = MovingTasks(scheduler: earlierScheduler, newIDs: newIDs)
        self.movingTasks[set] = movingTasks
        return try await scheduler.register(tasks, as: set, revision: revision, run: run, from: movingTasks)
    }

    /// The outcomes in the old scheduler that aren't in the new one.
    ///
    /// These are the outcomes of tasks that haven't moved, for example because the app doesn't have them any more. As long as nobody is signed in, these are
    /// all outcomes.
    public func unimportedOutcomes() throws -> [Outcome] {
        let imported = scheduler.recordIDs
        return try earlierScheduler.context.fetch(FetchDescriptor<Outcome>()).filter { !imported.contains($0.completionID) }
    }

    /// Deletes everything in the old scheduler, for example when the user signs out.
    ///
    /// The old scheduler doesn't know whose data it contains, so its data shouldn't stay on the device after that. Before you call this, check whether there are
    /// ``unimportedOutcomes()`` or changes that the server doesn't have yet, which `FHIRScheduler.pendingChanges` contains. They would be lost.
    ///
    /// Tasks that have moved stay in the new scheduler, also for the next user.
    public func deleteEarlierData() throws {
        try earlierScheduler.deleteTasks(earlierScheduler.context.fetch(FetchDescriptor<GroveScheduler::Task>()))
        try earlierScheduler.updateMovedTasks { $0.owner = nil }
    }
}
#endif
