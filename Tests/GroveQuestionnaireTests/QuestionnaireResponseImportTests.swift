//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
import ModelsR4
import Testing

@Suite
struct QuestionnaireResponseImportTests {
    private static let authored = questionnaireResponseTestAuthoredAt

    private static func questionnaire(
        id: String,
        tasks: [GroveQuestionnaire.Questionnaire.Task],
        groupId: String? = nil
    ) -> GroveQuestionnaire.Questionnaire {
        GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: id,
                url: URL(string: "https://example.org/fhir/Questionnaire/\(id)"),
                version: "1.0.0",
                language: "en-US",
                title: "Import",
                explainer: ""
            ),
            sections: [.init(id: "section", tasks: tasks, fhirGroupId: groupId)]
        )
    }

    private static func export(
        _ responses: QuestionnaireResponses
    ) throws -> ModelsR4.QuestionnaireResponse {
        try ResourceBuilder().response(
            from: responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: authored,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
    }

    @Test("Boolean, text, integer, decimal, date and choice answers survive export and import")
    func scalarAnswersRoundTrip() throws {
        let questionnaire = Self.questionnaire(id: "scalars", tasks: [
            .init(id: "agree", title: "Agree", kind: .boolean),
            .init(id: "note", title: "Note", kind: .freeText(.init())),
            .init(id: "count", title: "Count", kind: .numeric(.init(inputMode: .numberPad(.integer), valueKind: .integer))),
            .init(id: "score", title: "Score", kind: .numeric(.init(inputMode: .numberPad(.decimal), valueKind: .decimal))),
            .init(id: "born", title: "Born", kind: .dateTime(.init(style: .dateOnly))),
            .init(
                id: "color",
                title: "Color",
                kind: .choice(.init(
                    options: [
                        .init(id: "red", title: "Red"),
                        .init(id: "blue", title: "Blue")
                    ],
                    allowsMultipleSelection: false
                ))
            )
        ])
        let original = QuestionnaireResponses(questionnaire: questionnaire)
        original.responses["agree"] = .init(value: .bool(true))
        original.responses["note"] = .init(value: .string("hello"))
        original.responses["count"] = .init(value: .number(3))
        original.responses["score"] = .init(value: .number(1.5))
        original.responses["born"] = .init(value: .date(DateComponents(year: 1990, month: 5, day: 4)))
        original.responses["color"] = .init(value: .choice(.init(selectedOptions: Set(["blue"]))))

        let exported = try Self.export(original)
        let imported = try QuestionnaireResponses(importing: exported, for: questionnaire)

        #expect(imported.id == original.id)
        #expect(imported.responses["agree"].value == .bool(true))
        #expect(imported.responses["note"].value == .string("hello"))
        #expect(imported.responses["count"].value == .number(3))
        #expect(imported.responses["score"].value == .number(1.5))
        #expect(imported.responses["born"].value == .date(DateComponents(year: 1990, month: 5, day: 4)))
        #expect(imported.responses["color"].value == .choice(.init(selectedOptions: Set(["blue"]))))
        #expect(imported.responses["missing"].value == .none)
    }

    @Test("A grouped section and a question nested under its parent survive the round trip")
    func structureRoundTrip() throws {
        let group = GroveQuestionnaire.Questionnaire.Task.Group(id: "vitals", title: "Vitals")
        var parent = GroveQuestionnaire.Questionnaire.Task(id: "smokes", title: "Smokes", kind: .boolean)
        parent.groupPath = [group]
        var child = GroveQuestionnaire.Questionnaire.Task(
            id: "packs",
            title: "Packs",
            kind: .numeric(.init(inputMode: .numberPad(.integer), valueKind: .integer))
        )
        child.groupPath = [group]
        child.parentTaskId = "smokes"
        let questionnaire = Self.questionnaire(id: "structure", tasks: [parent, child], groupId: "page")

        let original = QuestionnaireResponses(questionnaire: questionnaire)
        original.responses["smokes"] = .init(value: .bool(true))
        original.responses["packs"] = .init(value: .number(2))

        let imported = try QuestionnaireResponses(importing: try Self.export(original), for: questionnaire)
        #expect(imported.responses["smokes"].value == .bool(true))
        #expect(imported.responses["packs"].value == .number(2))
    }

    @Test("A follow-up answered beneath a selected choice returns under that choice")
    func followUpRoundTrip() throws {
        let followUp = GroveQuestionnaire.Questionnaire.Task(id: "detail", title: "Detail", kind: .freeText(.init()))
        let questionnaire = Self.questionnaire(id: "follow-up", tasks: [
            .init(
                id: "symptom",
                title: "Symptom",
                kind: .choice(.init(
                    options: [.init(id: "pain", title: "Pain")],
                    allowsMultipleSelection: false,
                    followUpTasks: [followUp]
                ))
            )
        ])
        let original = QuestionnaireResponses(questionnaire: questionnaire)
        var nested = QuestionnaireResponses.Responses()
        nested["detail"] = .init(value: .string("sharp"))
        original.responses["symptom"] = .init(
            value: .choice(.init(selectedOptions: Set(["pain"]))),
            nestedResponses: [.choiceOption("pain"): nested]
        )

        let imported = try QuestionnaireResponses(importing: try Self.export(original), for: questionnaire)
        #expect(imported.responses["symptom"].value == .choice(.init(selectedOptions: Set(["pain"]))))
        #expect(
            imported.responses["symptom"].nestedResponses[.choiceOption("pain")]?["detail"].value == .string("sharp")
        )
    }

    @Test("An attachment's bytes and type survive the round trip")
    func attachmentRoundTrip() throws {
        let questionnaire = Self.questionnaire(id: "files", tasks: [
            .init(id: "photo", title: "Photo", kind: .fileAttachment(.init(contentTypes: [], allowsMultipleSelection: false)))
        ])
        let source = FileManager.default.temporaryDirectory.appending(path: "import-photo.txt")
        try Data("scan".utf8).write(to: source)
        let attachment = try QuestionnaireResponses.CollectedAttachment(url: source, contentType: .init(rawValue: "text/plain"))
        let original = QuestionnaireResponses(questionnaire: questionnaire)
        original.responses["photo"] = .init(value: .attachments([attachment]))

        let imported = try QuestionnaireResponses(importing: try Self.export(original), for: questionnaire)
        guard case .attachments(let files) = imported.responses["photo"].value, let file = files.first else {
            Issue.record("The attachment was not restored")
            return
        }
        #expect(try Data(contentsOf: file.url) == Data("scan".utf8))
        #expect(file.contentType?.rawValue == "text/plain")
        #expect(file.filename == "import-photo.txt")
    }

    @Test("A response for another questionnaire, an unknown item, and a wrong value type are refused")
    func mismatchedResponsesAreRefused() throws {
        let questionnaire = Self.questionnaire(id: "strict", tasks: [
            .init(id: "agree", title: "Agree", kind: .boolean)
        ])
        let original = QuestionnaireResponses(questionnaire: questionnaire)
        original.responses["agree"] = .init(value: .bool(false))
        var exported = try Self.export(original)

        exported.questionnaire = "https://example.org/fhir/Questionnaire/other|1.0.0"
        #expect(throws: QuestionnaireResponseImportError.questionnaireMismatch(
            expected: "https://example.org/fhir/Questionnaire/strict|1.0.0",
            actual: "https://example.org/fhir/Questionnaire/other|1.0.0"
        )) {
            _ = try QuestionnaireResponses(importing: exported, for: questionnaire)
        }

        exported = try Self.export(original)
        exported.item = [QuestionnaireResponseItem(linkId: "unknown")]
        #expect(throws: QuestionnaireResponseImportError.unknownLinkId("unknown")) {
            _ = try QuestionnaireResponses(importing: exported, for: questionnaire)
        }

        exported = try Self.export(original)
        var item = try #require(exported.item?.first)
        item.answer = [.init(value: .string("yes"))]
        exported.item = [item]
        #expect(throws: QuestionnaireResponseImportError.self) {
            _ = try QuestionnaireResponses(importing: exported, for: questionnaire)
        }
    }

    @Test("Import does not put declared initial values back onto unanswered questions")
    func importDoesNotRestoreInitialValues() throws {
        var task = GroveQuestionnaire.Questionnaire.Task(id: "note", title: "Note", kind: .freeText(.init()))
        task.initialValue = .string("draft")
        let questionnaire = Self.questionnaire(id: "initials", tasks: [task])
        let blank = QuestionnaireResponses(questionnaire: questionnaire)
        blank.responses["note"] = .init(value: .none)

        let imported = try QuestionnaireResponses(importing: try Self.export(blank), for: questionnaire)
        #expect(imported.responses["note"].value == .none)
    }
}
