//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
public import GroveFHIRScheduler
public import GroveSchedulerMigration
public import GroveStudyDefinition


@available(iOS 18, macOS 15, watchOS 11, *)
extension SchedulerMigration {
    /// Registers the tasks of a study for a user, and moves what they have done with `StudyManager` before.
    ///
    /// This does the same as `FHIRScheduler.register(_:for:)`. Use it as long as there can be users whose data hasn't moved. `StudyManager` can keep registering
    /// the study. It doesn't show the tasks that have moved any more, and doesn't remind about them.
    ///
    /// If the user has started over, only what they have done since then counts for their new tasks. What they did before stays in the old scheduler if it hasn't
    /// moved yet, see `unimportedOutcomes()`.
    ///
    /// If the user has left the study, this only ends the tasks. What they did with `StudyManager` stays in the old scheduler then, see `unimportedOutcomes()`.
    ///
    /// - Parameters:
    ///   - study: The study.
    ///   - participation: When the user takes part in it. It has to be the same on all of their devices.
    /// - Returns: Whether the tasks were registered or ended, and everything was imported that belongs to them.
    /// - Throws: An error if a file of the study is missing or can't be read, if the study's revision is too high, if the old data can't be read, or if the new
    ///     data couldn't be stored.
    @discardableResult
    public func register(_ study: StudyBundle, for participation: StudyParticipation) async throws -> FHIRScheduler.TaskSetStatus {
        try await scheduler.register(study, for: participation) { tasks, enrollment, set, run in
            try await self.register(
                tasks.definitions,
                as: set,
                revision: tasks.revision,
                run: run.number,
                renamed: tasks.newIDs,
                of: MovingEnrollment(
                    idPrefix: StudyDefinition.schedulerTaskIDPrefix + study.id.uuidString,
                    number: enrollment.number,
                    start: enrollment.number > 1 ? enrollment.start : nil
                ),
                afterEnding: run.endedRuns,
                preparation: run.preparation
            )
        }
    }
}
#endif
