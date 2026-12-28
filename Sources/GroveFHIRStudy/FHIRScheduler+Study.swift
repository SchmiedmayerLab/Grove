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
    /// Schedules that the scheduler doesn't support are left out. These are the ones that start when the user has done something else, and all other schedules
    /// of the component that has to be done before. An app that needs them keeps `StudyManager`, which still shows them.
    ///
    /// - Parameters:
    ///   - study: The study.
    ///   - participation: When the user takes part in it. It has to be the same on all of their devices.
    /// - Returns: Whether the changes were made. If one of them is still waiting, for example for the server, this is `TaskSetStatus.waiting`.
    /// - Throws: An error if a file of the study is missing or can't be read, if the study's revision is too high, or if the tasks couldn't be stored on this
    ///     device. In the last case, the scheduler tries again by itself.
    @discardableResult
    public func register(_ study: StudyBundle, for participation: StudyParticipation) async throws -> TaskSetStatus {
        try await register(study, for: participation) { tasks, _, set, run in
            try await self.register(tasks.definitions, as: set, revision: tasks.revision, run: run)
        }
    }

    /// Ends the periods that are over, and registers the tasks if the user is taking part.
    ///
    /// - Parameter register: Registers the tasks of an enrollment as a run of a task set.
    func register(
        _ study: StudyBundle,
        for participation: StudyParticipation,
        with register: (_ tasks: StudyTasks, _ enrollment: StudyTasks.Enrollment, _ set: String, _ run: Int) async throws -> TaskSetStatus
    ) async throws -> TaskSetStatus {
        let set = StudyTasks.set(of: study.id)
        let today = today
        var statuses: Set<TaskSetStatus> = []
        // Every device does this for all periods, because another one can have added tasks to them before it knew that they were over.
        for (index, period) in participation.periods.enumerated() {
            if let end = period.end, end <= today {
                statuses.insert(try await self.end(set, run: index + 1, on: end))
            }
        }
        let enrollment = StudyTasks.Enrollment(of: participation)
        if enrollment.end.map({ today < $0 }) ?? true {
            let tasks = try await StudyTasks.read(from: study, for: enrollment, today: today)
            for (schedule, omission) in tasks.omissions {
                logger.notice("The schedule \(schedule) of the study \(study.id) is left out: \(String(describing: omission))")
            }
            statuses.insert(try await register(tasks, enrollment, set, participation.periods.count))
        }
        return statuses.contains(.cancelled) ? .cancelled : statuses.contains(.waiting) ? .waiting : .done
    }
}
