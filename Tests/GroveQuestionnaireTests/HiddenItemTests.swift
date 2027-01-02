//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
@testable import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
@testable import GroveQuestionnaireUI
import ModelsR4
import Testing


/// Everything beneath an item that is hidden during capture is hidden as well, and keeps its answers.
@Suite
struct HiddenItemTests {
    private typealias Form = GroveQuestionnaire.Questionnaire

    private static let hidden = #""extension": [{"url": "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden", "valueBoolean": true}]"#

    private static let hiddenMarks = [
        hidden,
        #""extension": [{"url": "http://hl7.org/fhir/StructureDefinition/questionnaire-usageMode", "valueCode": "display"}]"#,
        #""extension": [{"url": "http://hl7.org/fhir/StructureDefinition/questionnaire-usageMode", "valueCode": "display-non-empty"}]"#
    ]

    private static let shownMarks = [
        #""extension": [{"url": "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden", "valueBoolean": false}]"#,
        #""extension": [{"url": "http://hl7.org/fhir/StructureDefinition/questionnaire-usageMode", "valueCode": "capture"}]"#
    ]

    /// Items that enclose the required question `inner` in an item with the mark, beside the shown question `other`.
    private static let placements: [@Sendable (_ mark: String) -> String] = [
        { #"{"linkId": "group", "type": "group", \#($0), "item": [\#(inner)]}, \#(other)"# },
        { #"{"linkId": "page", "type": "group", "item": [{"linkId": "group", "type": "group", \#($0), "item": [\#(inner)]}, \#(other)]}"# },
        {
            #"{"linkId": "group", "type": "group", \#($0), "item": [{"linkId": "nested", "type": "group", "text": "N", "item": [\#(inner)]}]}, \#(other)"#
        },
        {
            #"""
            {"linkId": "page", "type": "group", "item": [
             {"linkId": "group", "type": "group", \#($0), "item": [{"linkId": "nested", "type": "group", "text": "N", "item": [\#(inner)]}]},
             \#(other)]}
            """#
        },
        { #"{"linkId": "outer", "type": "boolean", "text": "Outer", "initial": [{"valueBoolean": true}], \#($0), "item": [\#(inner)]}, \#(other)"# },
        {
            #"""
            {"linkId": "outer", "type": "boolean", "text": "Outer", "initial": [{"valueBoolean": true}], \#($0), "item": [
             {"linkId": "middle", "type": "boolean", "text": "Middle", "initial": [{"valueBoolean": true}], "item": [
              {"linkId": "group", "type": "group", "text": "G", "item": [\#(inner)]}]}]}, \#(other)
            """#
        }
    ]

    private static let inner = #"{"linkId": "inner", "type": "string", "text": "Inner", "required": true}"#
    private static let other = #"{"linkId": "other", "type": "string", "text": "Other"}"#

    private static func resource(_ items: String) throws -> ModelsR4.Questionnaire {
        try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: Data("""
            {"resourceType": "Questionnaire", "url": "https://example.org/fhir/Questionnaire/hidden", "version": "1.0.0", "language": "en-US",
             "status": "active", "title": "Hidden", "subjectType": ["Patient"], "item": [\(items)]}
            """.utf8))
    }

    private static func form(_ items: String) throws -> Form {
        try Form(resource(items), clock: questionnaireResponseTestClock)
    }

    private static func isShown(_ id: String, in responses: QuestionnaireResponses) throws -> Bool {
        responses.renders(try #require(responses.questionnaire.sections.flatMap(\.tasks).first { $0.id == id }))
    }

    /// The linkIds of the items with a hidden mark, in document order.
    private static func marked(_ items: [QuestionnaireItem]?) -> [String] { // swiftlint:disable:this discouraged_optional_collection
        (items ?? []).flatMap { item in
            (item.hidden ? [item.linkId.value?.string ?? ""] : []) + marked(item.item)
        }
    }

    @Test(arguments: hiddenMarks, placements.indices)
    func itemsBeneathAHiddenItemAreHidden(mark: String, placement: Int) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.form(Self.placements[placement](mark)))
        #expect(try !Self.isShown("inner", in: responses))
        #expect(try Self.isShown("other", in: responses))
        // The required question that nobody can answer does not keep the participant from going on.
        for section in responses.questionnaire.sections {
            #expect(responses.isComplete(in: section))
            #expect(responses.tasksPreventingCompletion(of: section).isEmpty)
        }
    }

    @Test(arguments: shownMarks, placements.indices)
    func itemsBeneathAShownItemAreShown(mark: String, placement: Int) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.form(Self.placements[placement](mark)))
        #expect(try Self.isShown("inner", in: responses))
        #expect(!responses.questionnaire.sections.allSatisfy { responses.isComplete(in: $0) })
    }

    /// Help marked as hidden is not shown with its question.
    @Test
    func hiddenHelpIsNotShown() throws {
        let control = #""url": "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl""#
        let help = #"{\#(control), "valueCodeableConcept": {"coding": [{"system": "http://hl7.org/fhir/questionnaire-item-control", "code": "help"}]}}"#
        func question(_ mark: String) -> String {
            #"{"linkId": "q", "type": "string", "text": "Q", "item": [{"linkId": "help", "type": "display", "text": "Help", "extension": [\#(help)\#(mark)]}]}"#
        }
        let shown = try #require(Self.form(question("")).sections.first?.tasks.first)
        #expect(shown.footer.base == "Help")
        let form = try Self.form(question(#", {"url": "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden", "valueBoolean": true}"#))
        #expect(form.sections.first?.tasks.first?.footer.base.isEmpty == true)
        #expect(try !Self.isShown("help", in: QuestionnaireResponses(questionnaire: form)))
    }

    /// An export marks the items the author marked, so a second import and export change nothing.
    @Test(arguments: [
        (#"{"linkId": "group", "type": "group", \#(hidden), "item": [\#(inner)]}"#, ["group"]),
        (#"{"linkId": "page", "type": "group", "item": [{"linkId": "group", "type": "group", \#(hidden), "item": [\#(inner)]}]}"#, ["group"]),
        (#"{"linkId": "group", "type": "group", \#(hidden), "item": [{"linkId": "inner", "type": "string", "text": "I", \#(hidden)}]}"#, ["group", "inner"]),
        (#"{"linkId": "outer", "type": "boolean", "text": "Outer", \#(hidden), "item": [\#(inner)]}"#, ["outer"])
    ])
    func anExportKeepsTheMarksOfTheAuthor(items: String, expected: [String]) throws {
        let source = try Self.resource(items)
        #expect(Self.marked(source.item) == expected)
        let form = try Form(source, clock: questionnaireResponseTestClock)
        let exported = try ModelsR4.Questionnaire(form)
        #expect(Self.marked(exported.item) == expected)
        let imported = try Form(exported, clock: questionnaireResponseTestClock)
        #expect(imported.sections == form.sections)
        #expect(imported.sections.flatMap(\.tasks).allSatisfy { $0.isHidden })
    }

    /// A group declared in Swift is hidden with everything inside it, and exported with the mark on the group.
    @Test
    func aDeclaredGroupCanBeHidden() throws {
        let url = try #require(URL(string: "https://example.org/fhir/Questionnaire/hidden"))
        let form = Form(url: url, version: "1.0.0", language: "en-US", title: "Hidden") {
            Section("page") {
                Group("group") {
                    BooleanQuestion("inner", "Inner")
                }
                .hidden()
                BooleanQuestion("other", "Other")
            }
        }
        let responses = QuestionnaireResponses(questionnaire: form)
        #expect(try !Self.isShown("inner", in: responses))
        #expect(try Self.isShown("other", in: responses))
        #expect(Self.marked(try ModelsR4.Questionnaire(form).item) == ["group"])
    }

    /// The state follows the tasks and the section they are in, whatever the order of the tasks.
    @Test
    func theStateFollowsTheTasks() {
        let nested = Form.Task(id: "nested", title: "Nested", kind: .boolean, parentTaskId: "question")
        var section = Form.Section(id: "a", tasks: [nested, .init(id: "question", title: "Question", kind: .boolean)])
        #expect(section.tasks.map(\.isHidden) == [false, false])
        section.tasks[1].isHidden = true
        #expect(section.tasks.map(\.isHidden) == [true, true])
        #expect(section.tasks.map(\.isMarkedHidden) == [false, true])
        section.tasks[1].isHidden = false
        #expect(section.tasks.map(\.isHidden) == [false, false])
        var hidden = Form.Section(id: "b", tasks: [nested], isHidden: true)
        hidden.tasks.append(.init(id: "added", title: "Added", kind: .boolean))
        #expect(hidden.tasks.map(\.isHidden) == [true, true])
        hidden.fhirGroupId = nil
        #expect(hidden.fhirGroupId == "b")
        #expect(Form.Section(id: "c", tasks: hidden.tasks).tasks.map(\.isHidden) == [false, false])
    }

    /// A hidden section is exported as the group that carries the mark.
    @Test
    func aHiddenSectionIsAGroup() throws {
        let url = try #require(URL(string: "https://example.org/fhir/Questionnaire/hidden"))
        let form = Form(metadata: .init(id: "", url: url, version: "1.0.0", language: "en-US", title: "Hidden", explainer: ""), sections: [
            .init(id: "private", tasks: [.init(id: "inner", title: "Inner", kind: .boolean)], isHidden: true),
            .init(id: "", tasks: [.init(id: "other", title: "Other", kind: .boolean)])
        ])
        let items = try #require(ModelsR4.Questionnaire(form).item)
        #expect(items.map { $0.linkId.value?.string } == ["private", "other"])
        #expect(Self.marked(items) == ["private"])
    }

    /// Initial and calculated values beneath a hidden group are recorded, exported and read by other conditions.
    @Test
    func hiddenItemsKeepTheirValues() throws {
        let form = try Self.form(#"""
            {"linkId": "group", "type": "group", \#(Self.hidden), "item": [
             {"linkId": "start", "type": "integer", "text": "Start", "initial": [{"valueInteger": 2}]},
             {"linkId": "sum", "type": "integer", "text": "Sum", "readOnly": true, "extension": [{
              "url": "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-calculatedExpression",
              "valueExpression": {"language": "text/fhirpath", "expression": "%resource.descendants().where(linkId = 'start').answer.value + 1"}}]}]},
            {"linkId": "more", "type": "string", "text": "More", "enableWhen": [{"question": "sum", "operator": "=", "answerInteger": 3}]}
            """#)
        let responses = QuestionnaireResponses(questionnaire: form)
        #expect(try Self.isShown("more", in: responses))
        #expect(try !Self.isShown("sum", in: responses))
        let exported = try ModelsR4.QuestionnaireResponse(
            responses,
            subject: Reference(reference: "Patient/example"),
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        let group = try #require(exported.item?.first { $0.linkId.value?.string == "group" })
        #expect(group.item?.map { $0.linkId.value?.string } == ["start", "sum"])
        #expect(group.item?.map { $0.answer?.first?.value } == [.integer(2), .integer(3)])
    }

    /// Whether an item is hidden during capture decides nothing about its enablement.
    @Test
    func enablementIgnoresTheMark() throws {
        func enabled(_ mark: String) throws -> [Bool?] { // swiftlint:disable:this discouraged_optional_boolean
            let resource = try JSONEncoder().encode(Self.resource(Self.placements[1](mark)))
            return try QuestionnaireEnablement(questionnaire: resource).evaluate(answers: Data("[]".utf8)).occurrences.map(\.isEnabled)
        }
        let states = try enabled(Self.hidden)
        #expect(states == [true, true, true, true])
        #expect(try enabled(Self.shownMarks[0]) == states)
    }
}
