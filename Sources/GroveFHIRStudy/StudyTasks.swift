//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRScheduler
import GroveStudyDefinition


/// The tasks that a study has for a user, as all platforms register them.
///
/// The rules are in `docs/fhir-scheduler/studies.md`. They have to be the same on every platform, because each device ends the tasks that it doesn't know.
@available(iOS 18, macOS 15, watchOS 11, *)
struct StudyTasks: Sendable {
    /// The reason why a schedule of a study has no task.
    enum Omission: Error, Hashable, Sendable {
        /// It starts when the user has done a component, but nothing else in the study makes them do it.
        case hasNoTrigger
        /// It starts with an event that never happens.
        case unsupportedEvent
        case hasNoComponent
        /// The user doesn't have to do anything for the component, because it only collects health data.
        case isHealthData
        case hasNoTitle
        /// Another schedule has the same id.
        case isDuplicate
        /// It is due when the user doesn't take part any more.
        case isAfterEnd
        case isInvalid(String)

        /// What is wrong in the study, or `nil` if the schedule is left out on purpose.
        var mistake: String? {
            switch self {
            case .hasNoTrigger: "It follows a component that no other schedule contains."
            case .unsupportedEvent: "No task can start when the user leaves or the study ends."
            case .hasNoComponent: "Its component isn't in the study."
            case .hasNoTitle: "Its component has no title."
            case .isDuplicate: "Another schedule has the same id."
            case .isInvalid(let reason): reason
            case .isHealthData, .isAfterEnd: nil
            }
        }
    }

    /// The version of the rules by which a study becomes tasks. It increases whenever they change, on all platforms.
    private static let rulesVersion = 1
    /// How many revisions a study can have before the number would change ``rulesVersion``.
    private static let studyRevisionLimit = 1_000_000

    let definitions: [TaskDefinition]
    /// Why schedules have no task, by their ids. Several schedules can have the same id by mistake.
    let omissions: [UUID: [Omission]]
    /// The new ids of the tasks, by the ids that they have in the old scheduler.
    let newIDs: [String: String]
    let revision: Int

    /// Turns a study into tasks.
    ///
    /// - Parameters:
    ///   - study: The study.
    ///   - enrollment: The enrollment.
    /// - Throws: An error if a file of the study is missing or can't be read. Nothing may be registered then, because the task would end on all devices.
    init(of study: StudyBundle, for enrollment: Enrollment) throws {
        let definition = study.studyDefinition
        guard definition.studyRevision < Self.studyRevisionLimit else {
            throw FHIRScheduler.InvalidTaskSet.set(
                Self.set(of: definition.id),
                reason: "The study has the revision \(definition.studyRevision), but the largest possible one is \(Self.studyRevisionLimit - 1)."
            )
        }
        // The rules count first. Otherwise, an old release with a new revision of the study would end the tasks that only newer rules know.
        self.revision = Self.rulesVersion * Self.studyRevisionLimit + Int(definition.studyRevision)

        var definitions: [TaskDefinition] = []
        var omissions: [UUID: [Omission]] = [:]
        var newIDs: [String: String] = [:]
        var schedules: Set<UUID> = []
        for schedule in definition.componentSchedules {
            do {
                guard schedules.insert(schedule.id).inserted else {
                    throw Omission.isDuplicate
                }
                var task = try TaskDefinition(schedule, of: study, for: enrollment)
                // The tasks count from the day on which the user has joined, and not from the one on which a device registers them.
                task.earliestDay = enrollment.lastStart
                task.appliesFromEarliestDay = true
                definitions.append(task)
                newIDs[definition.schedulerTaskID(of: schedule)] = task.id
            } catch let omission as Omission {
                omissions[schedule.id, default: []].append(omission)
            }
        }
        self.definitions = definitions
        self.omissions = omissions
        self.newIDs = newIDs
    }

    /// Turns a study into tasks like ``init(of:for:)``, but not on the main thread, because this reads and decodes many files.
    nonisolated static func read(from study: StudyBundle, for enrollment: Enrollment) async throws -> StudyTasks {
        try StudyTasks(of: study, for: enrollment)
    }

    /// The name of the task set of a study. All enrollments share it, so that a new one also ends what is left of an earlier one.
    static func set(of study: StudyDefinition.ID) -> FHIRScheduler.TaskSet {
        FHIRScheduler.TaskSet("https://grovealliance.org/fhir/study/task-sets/" + study.lowercase)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension StudyTasks {
    /// The last enrollment of a user.
    struct Enrollment: Hashable, Sendable {
        /// The number of the enrollment.
        let number: Int
        /// Its first day, from which the tasks count.
        let start: LocalDate
        /// The day on which the user joined the last time. It is a later one than ``start`` if the enrollment has had a break.
        let lastStart: LocalDate
        /// The first day on which the user won't take part any more, if it is known.
        let end: LocalDate?

        init(of participation: StudyParticipation) {
            let last = participation.periods[participation.periods.count - 1]
            self.number = last.enrollment
            self.start = participation.periods.first { $0.enrollment == last.enrollment }?.start ?? last.start
            self.lastStart = last.start
            self.end = last.end
        }
    }
}
