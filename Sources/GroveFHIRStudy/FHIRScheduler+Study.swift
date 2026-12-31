//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import GroveFHIRScheduler
import GroveFoundation
public import GroveStudyDefinition


private let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "GroveFHIRStudy")


/// A run of the task set of a study that is about to be registered.
@available(iOS 18, macOS 15, watchOS 11, *)
struct StudyRun {
    let number: Int
    /// The earlier runs, which end first.
    let endedRuns: [FHIRScheduler.EndedRun]
    /// The number of the call that has read the study.
    let preparation: Int
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRScheduler {
    /// Registers the tasks of a study for a user, and ends them if the user has left it.
    ///
    /// ```swift
    /// try await scheduler.register(study, for: participation)
    /// ```
    ///
    /// Call this whenever the app starts, right after the user has joined, and whenever the study or the participation has changed. Try to load the current
    /// version of the study before that. If the app has used `StudyManager` before, call `SchedulerMigration.register(_:for:)` instead.
    ///
    /// Schedules that can't have a task are left out, and the others are registered. The log says why. If this is a mistake in the study, for example because it
    /// has no title for the component, it is also in the scheduler's `issues`, as `taskLeftOut(id:set:reason:)`.
    ///
    /// - Parameters:
    ///   - study: The study.
    ///   - participation: When the user takes part in it. It has to be the same on all of their devices.
    /// - Returns: Whether the changes were made. If one of them is still waiting, for example for the server, this is `TaskSetStatus.waiting`. If the user has
    ///     signed out in the meantime, or a later call for the same study was faster, nothing was done, and this is `TaskSetStatus.cancelled`.
    /// - Throws: An error if a file of the study is missing or can't be read, if the study's revision is too high, or if the tasks couldn't be stored on this
    ///     device. In the last case, the scheduler tries again by itself.
    @discardableResult
    public func register(_ study: StudyBundle, for participation: StudyParticipation) async throws -> TaskSetStatus {
        try await register(study, for: participation) { tasks, _, set, run in
            try await self.setTasks(
                tasks.definitions,
                of: set,
                revision: tasks.revision,
                run: run.number,
                afterEnding: run.endedRuns,
                preparation: run.preparation,
                from: nil
            )
        }
    }

    /// Ends the periods that are over, and registers the tasks if the user is taking part.
    ///
    /// - Parameter register: Registers the tasks of an enrollment as a run of a task set.
    func register(
        _ study: StudyBundle,
        for participation: StudyParticipation,
        with register: (StudyTasks, StudyTasks.Enrollment, _ set: TaskSet, StudyRun) async throws -> TaskSetStatus
    ) async throws -> TaskSetStatus {
        let set = StudyTasks.set(of: study.id)
        let periods = participation.periods
        let enrollment = StudyTasks.Enrollment(of: participation)
        let today = today
        // Every device does this for all periods, because another one can have added tasks to them before it knew that they were over. If another period
        // follows, the user has left in any case. It can still be the day before on this device.
        let endedRuns = periods.enumerated().compactMap { index, period in
            period.end.flatMap { $0 <= today || index < periods.count - 1 ? EndedRun(run: index + 1, date: $0) : nil }
        }
        let preparation = beginPreparing()
        guard endedRuns.count < periods.count else {
            // An earlier call that still reads the study must not register it afterwards.
            _ = endPreparing(preparation, of: set)
            return try await end(set, runs: endedRuns, preparation: preparation)
        }
        let result: Result<StudyTasks, any Error>
        do {
            result = .success(try await StudyTasks.read(from: study, for: enrollment))
        } catch {
            result = .failure(error)
        }
        // The user can have signed out while the study was read, or a later call can have been faster.
        guard endPreparing(preparation, of: set) else {
            return .cancelled
        }
        switch result {
        case .success(let tasks):
            let omissions = tasks.omissions
                .sorted { $0.key.uuidString < $1.key.uuidString }
                .flatMap { schedule, omissions in omissions.map { (schedule, $0) } }
            for (schedule, omission) in omissions {
                let message = "The schedule \(schedule) of the study \(study.id) is left out: \(omission)"
                #if canImport(Darwin)
                // Nothing in it is about the user, and the system would otherwise hide it.
                logger.notice("\(message, privacy: .public)")
                #else
                logger.notice("\(message)")
                #endif
            }
            report(leftOut: omissions.compactMap { schedule, omission in omission.mistake.map { (schedule.uuidString, $0) } }, of: set)
            return try await register(tasks, enrollment, set, StudyRun(number: periods.count, endedRuns: endedRuns, preparation: preparation))
        case .failure(let error):
            if !endedRuns.isEmpty {
                try await end(set, runs: endedRuns, preparation: preparation)
            }
            throw error
        }
    }
}
