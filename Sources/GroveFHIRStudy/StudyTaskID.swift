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


/// The schedule of a study that a task comes from.
///
/// To find out what the user has to do for a task, use `StudyDefinition.component(for:in:)`.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct StudyTaskID: Hashable, Sendable {
    private static let prefix = "study"

    /// The number of the enrollment that the task belongs to, see ``StudyParticipation/Period/enrollment``.
    public let enrollment: Int
    /// The id of the schedule.
    public let schedule: StudyDefinition.ComponentSchedule.ID

    /// The value of the task's identifier.
    var value: String {
        [Self.prefix, String(enrollment), schedule.lowercase].joined(separator: ".")
    }

    init(enrollment: Int, schedule: StudyDefinition.ComponentSchedule.ID) {
        self.enrollment = enrollment
        self.schedule = schedule
    }

    /// Reads the identifier of a task.
    ///
    /// - Returns: `nil` if the task doesn't come from a study.
    public init?(_ task: TaskIdentifier) {
        let parts = task.value.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0] == Self.prefix,
              let enrollment = Int(parts[1]), enrollment > 0, let schedule = UUID(uuidString: parts[2]) else {
            return nil
        }
        self.init(enrollment: enrollment, schedule: schedule)
        guard value == task.value else {
            return nil
        }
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
        guard let task = StudyTaskID(occurrence.id.task), task.enrollment == participation.periods.last?.enrollment,
              let id = occurrence.version?.component.flatMap(Component.ID.init(canonicalURL:)) else {
            return nil
        }
        return component(withId: id)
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
