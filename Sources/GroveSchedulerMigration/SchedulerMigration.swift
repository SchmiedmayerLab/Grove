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


/// The enrollment in a study whose tasks move.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct MovingEnrollment: Hashable, Sendable {
    /// The beginning of the ids that all tasks of the study have in the old scheduler, also those that the study doesn't have any more.
    let idPrefix: String
    /// The number of the enrollment.
    let number: Int
    /// The first date that the tasks are about, or `nil` for the first enrollment. What the user did before that stays in the old scheduler, and tasks that were
    /// due once before that don't come back.
    let start: LocalDate?

    package init(idPrefix: String, number: Int, start: LocalDate?) {
        self.idPrefix = idPrefix
        self.number = number
        self.start = start
    }
}


/// Moves the tasks of an app from `GroveScheduler` to `GroveFHIRScheduler`, together with what the user has already done.
///
/// ```swift
/// @Environment(SchedulerMigration.self) private var migration
///
/// try await migration.setTasks(
///     [TaskDefinition(id: "bp", title: .init(localized: "Measure your blood pressure"), schedule: .weekly(on: .monday, at: "09:00"))],
///     of: .main,
///     revision: 1,
///     renamed: ["blood-pressure": "bp"]
/// )
/// ```
///
/// Afterwards, the tasks and their completions are in the `FHIRScheduler`. The old `Scheduler` doesn't show the tasks any more, and doesn't remind about them.
/// The next time that the app starts, they are deleted there, if the server has confirmed everything by then.
///
/// ## Topics
///
/// ### Creating the module
/// - ``init()``
/// - ``init(skipReason:)``
///
/// ### Moving tasks
/// - ``setTasks(_:of:revision:run:renamed:)``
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
        // A screen that was open while its task moved can still complete it in the old scheduler.
        outcomeSubscription = earlierScheduler.observeNewOutcomes { [weak self] outcome in
            guard let self else {
                return
            }
            do {
                // This also reads the record if that wasn't possible when the app was launched.
                try MovingTasks.recordCompletion(outcome, in: earlierScheduler)
            } catch {
                logger.error("The completion of '\(outcome.task.id)' couldn't be recorded. It is imported if it is still there: \(error)")
            }
            if let set = earlierScheduler.movedTasks.moves[outcome.task.id]?.set {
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
            try await scheduler.importCompletions(from: movingTasks, for: FHIRScheduler.TaskSet(set))
        } catch {
            logger.error("A completion couldn't be imported. It is imported the next time the app starts: \(error)")
        }
    }

    /// Sets all tasks of a task set, and moves those that the old scheduler has.
    ///
    /// - Important: Always pass the **complete** list. A task of the set that isn't in the list ends, also if it has moved before.
    ///
    /// Call this instead of `FHIRScheduler.setTasks(_:of:revision:run:)` whenever the app starts, as long as there can be users whose data hasn't moved. It does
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
    /// Moved tasks are deleted in the old scheduler when the app was started again and the server has confirmed everything. A task stays there if one of its
    /// outcomes couldn't be imported, see ``unimportedOutcomes()``. Values that an app has attached to tasks and outcomes aren't imported, and are deleted with
    /// them.
    ///
    /// Everything in the old scheduler moves to the user who is signed in when you call this. If different people can sign in on a device, call
    /// ``deleteEarlierData()`` when someone signs out. Otherwise, the next user gets everything that hasn't been deleted yet.
    ///
    /// - Parameters:
    ///   - tasks: All tasks of the set, also those that have moved before.
    ///   - set: The name of the task set, which is `.main` for most apps.
    ///   - revision: A number that the app increases whenever something in the set changes, also if another task moves.
    ///   - run: How often the set has been started.
    ///   - renamed: The ids of tasks in the old scheduler that are called differently now, and their new ids.
    /// - Returns: Whether the tasks were registered and everything was imported.
    /// - Throws: `FHIRScheduler.InvalidTaskSet` if the set or one of its tasks isn't valid, or an error if the old data couldn't be read or the new data couldn't be stored.
    ///     Nothing is lost then, and the scheduler tries again by itself. If the old data can never be read again, set the tasks with
    ///     `FHIRScheduler.setTasks(_:of:revision:run:)` instead.
    @discardableResult
    public func setTasks(
        _ tasks: [TaskDefinition],
        of set: FHIRScheduler.TaskSet,
        revision: Int,
        run: Int = 1,
        renamed: [String: String] = [:]
    ) async throws -> FHIRScheduler.TaskSetStatus {
        try await setTasks(
            tasks,
            of: set,
            revision: revision,
            run: run,
            renamed: renamed,
            of: nil,
            afterEnding: [],
            preparation: nil
        )
    }

    /// Sets all tasks of a task set, and moves those that the old scheduler has, but not everything that is in there.
    ///
    /// - Parameters:
    ///   - enrollment: The enrollment that the tasks belong to, if they are the ones of a study.
    ///   - endedRuns: Earlier runs of the set that end before that, the first one first.
    ///   - preparation: The number from `FHIRScheduler.beginPreparing()`, if the tasks were prepared.
    package func setTasks( // swiftlint:disable:this function_parameter_count
        _ tasks: [TaskDefinition],
        of set: FHIRScheduler.TaskSet,
        revision: Int,
        run: Int,
        renamed: [String: String],
        of enrollment: MovingEnrollment?,
        afterEnding endedRuns: [FHIRScheduler.EndedRun],
        preparation: Int?
    ) async throws -> FHIRScheduler.TaskSetStatus {
        let ids = Set(tasks.map(\.id))
        if let missing = renamed.values.sorted().first(where: { !ids.contains($0) }) {
            throw FHIRScheduler.InvalidTaskSet.task(id: missing, reason: "An old task should move to it, but it isn't part of the set.")
        }
        // An old id that is listed belongs to the task it was renamed to, also if a new task uses the same id.
        let newIDs = Dictionary(uniqueKeysWithValues: ids.map { ($0, $0) }).merging(renamed) { $1 }
        let uri = set.uri(in: scheduler.identifierSystem)
        try FHIRScheduler.TaskSetRevision(set: uri, run: run, revision: revision).validate(tasks, in: scheduler.identifierSystem)
        let tasksOfThePast = tasks.filter { $0.isOver(before: enrollment?.start) }.map(\.id)
        let movingTasks = MovingTasks(
            scheduler: earlierScheduler,
            set: uri,
            newIDs: newIDs,
            enrollment: enrollment,
            triggers: Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0.triggers) }).filter { !$0.value.isEmpty },
            tasksOfThePast: tasksOfThePast,
            skipReason: skipReason
        )
        self.movingTasks[uri] = movingTasks
        return try await scheduler.setTasks(
            tasks,
            of: set,
            revision: revision,
            run: run,
            afterEnding: endedRuns,
            preparation: preparation,
            from: movingTasks
        )
    }

    /// The outcomes in the old scheduler that aren't in the new one.
    ///
    /// These are the outcomes of tasks that haven't moved, for example because the app doesn't have them any more. As long as `FHIRScheduler.isConnected` is
    /// `false`, it isn't known which ones were imported, so these are all that the old scheduler still has.
    public func unimportedOutcomes() throws -> [Outcome] {
        let imported = scheduler.recordIDs
        return try earlierScheduler.context.fetch(FetchDescriptor<Outcome>()).filter { !imported.contains($0.completionID) }
    }

    /// Deletes all tasks and outcomes in the old scheduler, also those that haven't moved.
    ///
    /// Call this when the app doesn't need the old scheduler any more, or when the user signs out. Tasks that have moved stay in the new scheduler.
    ///
    /// Before you call this, check whether there are ``unimportedOutcomes()``, or changes that the server doesn't have yet, which
    /// `FHIRScheduler.pendingChanges` contains. They would be lost.
    public func deleteEarlierData() throws {
        try earlierScheduler.deleteAllData()
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// The ids of the tasks that this one follows.
    fileprivate var triggers: [String: Int] {
        if case .after(let triggers) = schedule.start { Dictionary(triggers.map { ($0.task, $0.days) }) { min($0, $1) } } else { [:] }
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
