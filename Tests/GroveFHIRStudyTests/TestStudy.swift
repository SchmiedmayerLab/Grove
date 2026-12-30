//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRScheduler
import GroveLocalization
import enum GroveScheduler.AllowedCompletionPolicy
@testable import GroveStudyDefinition


/// Creates study bundles for tests.
@available(iOS 18, macOS 15, watchOS 11, *)
struct TestStudy {
    typealias Schedule = StudyDefinition.ComponentSchedule

    static let id = uuid(0xAB)

    /// An app can have several studies.
    var id = Self.id
    var revision: UInt = 1
    var components: [StudyDefinition.Component] = []
    var schedules: [Schedule] = []
    var files: [StudyBundle.FileResourceInput] = []

    /// An id with letters, because Swift writes them in uppercase and other platforms don't.
    static func uuid(_ number: Int) -> UUID {
        UUID(uuidString: "ABCDEF00-0000-4000-8000-" + String(format: "%012X", number)) ?? UUID()
    }

    /// Adds an article with a title and a lede by the language of the file.
    mutating func addArticle(_ number: Int, _ texts: [String: (title: String?, lede: String?)]) throws {
        let fileRef = StudyBundle.FileReference(category: .informationalArticle, filename: "Article\(number)", fileExtension: "md")
        components.append(.informational(.init(id: Self.uuid(number), fileRef: fileRef)))
        for (language, text) in texts {
            let header = [text.title.map { "title: \($0)" }, text.lede.map { "lede: \($0)" }, "id: \(number)"].compactMap(\.self)
            try files.append(StudyBundle.FileResourceInput(
                fileRef: fileRef,
                localization: LocalizationKey(language) ?? .enUS,
                contents: "---\n\(header.joined(separator: "\n"))\n---\n\nText"
            ))
        }
    }

    /// Adds a questionnaire with a title and a purpose by the language of the file.
    mutating func addQuestionnaire(_ number: Int, _ texts: [String: (title: String?, purpose: String?)]) throws {
        let fileRef = StudyBundle.FileReference(category: .questionnaire, filename: "Questionnaire\(number)", fileExtension: "json")
        components.append(.questionnaire(.init(id: Self.uuid(number), fileRef: fileRef)))
        for (language, text) in texts {
            var questionnaire: [String: Any] = [
                "resourceType": "Questionnaire",
                "id": "questionnaire-\(number)",
                "url": "https://example.org/questionnaire-\(number)",
                "status": "active",
                "language": language,
                "item": [["linkId": "1", "type": "string", "text": "Text"]]
            ]
            questionnaire["title"] = text.title
            questionnaire["purpose"] = text.purpose
            files.append(StudyBundle.FileResourceInput(
                fileRef: fileRef,
                localization: LocalizationKey(language) ?? .enUS,
                contents: try JSONSerialization.data(withJSONObject: questionnaire)
            ))
        }
    }

    /// Adds a schedule for a component.
    mutating func addSchedule(
        _ number: Int,
        of component: Int,
        _ definition: Schedule.ScheduleDefinition,
        completionPolicy: AllowedCompletionPolicy = .anytime,
        notifications: Schedule.NotificationsConfig = .disabled
    ) {
        schedules.append(Schedule(
            id: Self.uuid(number),
            componentId: Self.uuid(component),
            scheduleDefinition: definition,
            completionPolicy: completionPolicy,
            notifications: notifications
        ))
    }

    func bundle() throws -> StudyBundle {
        let definition = StudyDefinition(
            studyRevision: revision,
            metadata: .init(
                id: id,
                title: [.enUS: "Study"],
                explanationText: [:],
                shortExplanationText: [:],
                participationCriterion: true
            ),
            components: components,
            componentSchedules: schedules
        )
        let url = URL.temporaryDirectory.appending(component: "\(UUID().uuidString).\(StudyBundle.fileExtension)", directoryHint: .isDirectory)
        return try StudyBundle.writeToDisk(at: url, definition: definition, files: files)
    }
}
