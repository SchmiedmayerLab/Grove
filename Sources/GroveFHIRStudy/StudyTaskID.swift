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


/// The part of a study that a task comes from.
///
/// An app uses this to find out what the user has to do for an occurrence:
///
/// ```swift
/// if let id = StudyTaskID(occurrence.id.task), let component = study.studyDefinition.component(withId: id.component) {
///     // Show the questionnaire, the article or the test.
/// }
/// ```
///
/// The component can be missing, because the study doesn't have it any more, or because another device has a newer version of the study already. The user can't
/// do such a task on this device.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct StudyTaskID: Hashable, Sendable {
    private static let prefix = "study"

    /// The number of the enrollment that the task belongs to, see ``StudyParticipation/Period/enrollment``.
    public let enrollment: Int
    /// The id of the study.
    public let study: StudyDefinition.ID
    /// The id of the study component that the user has to do.
    public let component: StudyDefinition.Component.ID
    /// The id of the component's schedule. A component can have several.
    public let schedule: StudyDefinition.ComponentSchedule.ID

    /// The value of the task's identifier.
    var value: String {
        ([Self.prefix, String(enrollment)] + [study, component, schedule].map(\.lowercase)).joined(separator: ".")
    }

    init(enrollment: Int, study: StudyDefinition.ID, schedule: StudyDefinition.ComponentSchedule) {
        self.enrollment = enrollment
        self.study = study
        self.component = schedule.componentId
        self.schedule = schedule.id
    }

    /// Reads the identifier of a task.
    ///
    /// - Returns: `nil` if the task doesn't come from a study.
    public init?(_ task: TaskIdentifier) {
        let parts = task.value.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 5, parts[0] == Self.prefix,
              let enrollment = Int(parts[1]), enrollment > 0,
              let study = UUID(uuidString: parts[2]), let component = UUID(uuidString: parts[3]), let schedule = UUID(uuidString: parts[4]) else {
            return nil
        }
        self.enrollment = enrollment
        self.study = study
        self.component = component
        self.schedule = schedule
        guard value == task.value else {
            return nil
        }
    }
}


extension UUID {
    /// The id as all platforms write it in stored data. Swift itself uses uppercase letters.
    var lowercase: String {
        uuidString.lowercased()
    }
}
