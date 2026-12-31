//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import GroveFHIRScheduler
public import GroveStudyDefinition


/// The part of a study that a task comes from. Every task of a study says this, so nobody has to read its id.
///
/// To find out what the user has to do for a task, use `StudyDefinition.component(for:in:)`.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct StudyTaskOrigin: Hashable, Sendable {
    /// The keys of the values that are stored with the task.
    private enum Key {
        static let study = "study.id"
        static let enrollment = "study.enrollment"
        static let schedule = "study.schedule"
    }

    /// The id of the study.
    public let study: StudyDefinition.ID
    /// The number of the enrollment that the task belongs to, see ``StudyParticipation/Period/enrollment``.
    public let enrollment: Int
    /// The id of the study component that the user has to do.
    public let component: StudyDefinition.Component.ID
    /// The id of the component's schedule. A component can have several.
    public let schedule: StudyDefinition.ComponentSchedule.ID

    /// The id of the task. It is the same on all devices, so that they know that they mean the same task.
    var taskID: String {
        Self.taskID(of: schedule, enrollment: enrollment)
    }

    /// What is stored with the task, except for the component, which has its own field.
    var userInfo: TaskDefinition.UserInfo {
        [Key.study: .string(study.lowercase), Key.enrollment: .integer(enrollment), Key.schedule: .string(schedule.lowercase)]
    }

    init(_ schedule: StudyDefinition.ComponentSchedule, of study: StudyDefinition.ID, enrollment: Int) {
        self.study = study
        self.enrollment = enrollment
        self.component = schedule.componentId
        self.schedule = schedule.id
    }

    /// Reads where the task of an occurrence comes from.
    ///
    /// - Returns: `nil` if the task doesn't come from a study, or if the occurrence was done, but its task hasn't arrived on this device yet.
    public init?(_ occurrence: TaskOccurrence) {
        guard let version = occurrence.version, case let userInfo = version.userInfo,
              let study = userInfo[Key.study]?.string.flatMap(UUID.init(uuidString:)),
              let enrollment = userInfo[Key.enrollment]?.integer,
              let component = version.component.flatMap(UUID.init(canonicalURL:)),
              let schedule = userInfo[Key.schedule]?.string.flatMap(UUID.init(uuidString:)) else {
            return nil
        }
        self.study = study
        self.enrollment = enrollment
        self.component = component
        self.schedule = schedule
    }

    /// The id of the task of a schedule.
    static func taskID(of schedule: StudyDefinition.ComponentSchedule.ID, enrollment: Int) -> String {
        "study.\(enrollment).\(schedule.lowercase)"
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension StudyDefinition {
    /// The component of the study that the user has to do for an occurrence.
    ///
    /// ```swift
    /// switch study.studyDefinition.component(for: occurrence, in: participation) {
    /// case .questionnaire(let component): // Ask the questions.
    /// case .informational(let component): // Show the article.
    /// case .timedWalkingTest(let component): // Start the test.
    /// case .customActiveTask(let component): // Start the active task.
    /// case .healthDataCollection, nil: // There is nothing to do.
    /// }
    /// ```
    ///
    /// - Parameters:
    ///   - occurrence: The occurrence.
    ///   - participation: When the user takes part in the study.
    /// - Returns: `nil` if the user can't do this on this device. The occurrence doesn't come from this study, or it belongs to an earlier enrollment. Or the study
    ///     doesn't have the component, because it was removed, or because another device already has a newer version of the study.
    public func component(for occurrence: TaskOccurrence, in participation: StudyParticipation) -> Component? {
        guard let origin = StudyTaskOrigin(occurrence), origin.study == id, origin.enrollment == participation.periods.last?.enrollment else {
            return nil
        }
        return component(withId: origin.component)
    }
}


extension UUID {
    /// The id as all platforms write it in stored data. Swift itself uses uppercase letters.
    var lowercase: String {
        uuidString.lowercased()
    }

    /// The canonical URL of the study component with this id.
    var canonicalURL: String {
        "urn:uuid:" + lowercase
    }

    /// Reads the canonical URL of a study component.
    fileprivate init?(canonicalURL: String) {
        guard let id = UUID(uuidString: String(canonicalURL.dropFirst("urn:uuid:".count))), id.canonicalURL == canonicalURL else {
            return nil
        }
        self = id
    }
}
