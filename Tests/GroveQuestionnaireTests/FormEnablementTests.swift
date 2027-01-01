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


/// The form's enablement as the shared evaluator decides it: expressions, undecided items, the removal of answers of
/// disabled questions, the export of completed responses, and conditions of pages.
@Suite
struct FormEnablementTests {
    private typealias JSONObject = [String: Any]

    private static func item(_ linkId: String, _ type: String, adding members: JSONObject = [:]) -> JSONObject {
        var item = members
        item["linkId"] = linkId
        item["type"] = type
        item["text"] = linkId
        return item
    }

    private static func expression(_ text: String) -> JSONObject {
        let url = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
        return ["extension": [["url": url, "valueExpression": ["language": "text/fhirpath", "expression": text]] as JSONObject]]
    }

    private static func when(_ question: String, _ operation: String, _ key: String, _ value: Any) -> JSONObject {
        ["enableWhen": [["question": question, "operator": operation, key: value] as JSONObject]]
    }

    private static func questionnaire(_ items: [JSONObject]) throws -> GroveQuestionnaire.Questionnaire {
        let resource: JSONObject = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/form-enablement", "version": "1.0.0",
            "status": "active", "language": "en-US", "item": items
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        return try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
    }

    private static func task(_ id: String, in responses: QuestionnaireResponses) throws -> GroveQuestionnaire.Questionnaire.Task {
        try #require(responses.questionnaire.task(withId: id))
    }

    private static func export(
        _ responses: QuestionnaireResponses,
        status: QuestionnaireResponseStatus = .completed
    ) throws -> ModelsR4.QuestionnaireResponse {
        try ModelsR4.QuestionnaireResponse(
            responses,
            status: status,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
    }

    // MARK: Expressions

    /// Exactly one true enables; exactly one false or an empty result disables; every other result and a failure leave the
    /// enablement unknown.
    @Test(arguments: [
        ("true", EnablementEvaluation.State.enabled),
        ("false", .disabled),
        ("%resource.item.where(linkId = 'none')", .disabled),
        ("1", .unknown),
        ("'true'", .unknown),
        ("true | false", .unknown),
        ("%resource.item.notAFunction()", .unknown)
    ])
    func expressionResultsFollowTheGuide(expression: String, state: EnablementEvaluation.State) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("target", "boolean", adding: Self.expression(expression))
        ]))
        #expect(responses.evaluateEnablement().states == [state])
        #expect(responses.shouldEnable(task: try Self.task("target", in: responses)) == (state == .enabled))
        #expect((responses.firstUndecidedItem()?.id == "target") == (state == .unknown))
    }

    /// An expression reads an answer whose fraction has only zeros as the whole second, since FHIRPath takes the seconds
    /// and their fraction as one value; the answer keeps its digits.
    @Test(arguments: [
        ("time", "valueTime", "12:00:00.000", "@T12:00:00"),
        ("dateTime", "valueDateTime", "2026-08-29T18:00:00.000+02:00", "@2026-08-29T16:00:00Z")
    ])
    func anExpressionReadsAFractionOfZerosAsTheWholeSecond(type: String, key: String, value: String, literal: String) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("moment", type, adding: ["initial": [[key: value]]]),
            Self.item("target", "boolean", adding: Self.expression("%resource.item.where(linkId = 'moment').answer.value = \(literal)"))
        ]))
        #expect(responses.evaluateEnablement().states == [.enabled, .enabled])
        guard case .date(_, let secondFraction) = responses.responses["moment"].value else {
            Issue.record("Expected a date answer")
            return
        }
        #expect(secondFraction == "000")
    }

    /// Without an engine, an expression leaves the enablement unknown, and the item keeps the responses from being submitted.
    @Test
    func anExpressionWithoutEngineIsUnknown() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [.init(id: "section", tasks: [.init(id: "target", title: "Target", kind: .boolean, enabledCondition: .expression("true"))])]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        #expect(questionnaire.expressionEngine == nil)
        #expect(responses.evaluateEnablement().states == [.unknown])
        #expect(responses.firstUndecidedItem()?.title == "Target")
    }

    /// An item that an enclosing group disables stays disabled; its failing expression is not evaluated.
    @Test
    func anItemDisabledForAnotherReasonStaysDisabled() throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("asked", "boolean"),
            Self.item("group", "group", adding: Self.when("asked", "=", "answerBoolean", true).merging([
                "item": [Self.item("target", "boolean", adding: Self.expression("%resource.item.notAFunction()"))]
            ]) { $1 })
        ]))
        responses.responses["asked"] = .init(value: .bool(false))
        #expect(responses.evaluateEnablement().states.last == .disabled)
        #expect(responses.firstUndecidedItem() == nil)
        #expect(responses.expressionFailures.isEmpty)
    }

    // MARK: Removing answers of disabled questions

    /// In a form with expressions, the answers are removed one at a time, in document order, each after a new evaluation.
    /// Removing the answer of `removed` disables `present` and enables `absent`, once before and once after it, and leaves
    /// `undecided` unknown.
    @Test
    func answersAreRemovedOneAtATimeWhereExpressionsReadThem() throws {
        let exists = "%resource.item.where(linkId = 'removed').answer.exists()"
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("gate", "boolean"),
            Self.item("absent-before", "boolean", adding: Self.expression("\(exists).not()")),
            Self.item("removed", "string", adding: Self.when("gate", "=", "answerBoolean", true)),
            Self.item("present", "boolean", adding: Self.expression(exists)),
            Self.item("absent-after", "boolean", adding: Self.expression("\(exists).not()")),
            Self.item("undecided", "boolean", adding: Self.expression("iif(\(exists), false, 1)"))
        ]))
        responses.responses["gate"] = .init(value: .bool(false))
        responses.responses["removed"] = .init(value: .string("Stored"))
        responses.responses["present"] = .init(value: .bool(true))
        #expect(try responses.shouldEnable(task: Self.task("present", in: responses)))
        #expect(try !responses.shouldEnable(task: Self.task("absent-before", in: responses)))
        #expect(responses.firstUndecidedItem() == nil)
        let evaluations = responses.enablementCache.evaluationCount
        responses.purgeResponsesToDisabledTasks()
        // Two answers removed, and one evaluation that finds none left.
        #expect(responses.enablementCache.evaluationCount - evaluations == 3)
        #expect(responses.responses["removed"].value == .none)
        #expect(responses.responses["present"].value == .none)
        #expect(try responses.shouldEnable(task: Self.task("absent-before", in: responses)))
        #expect(try responses.shouldEnable(task: Self.task("absent-after", in: responses)))
        #expect(responses.firstUndecidedItem()?.id == "undecided")
    }

    /// Without expressions, one evaluation decides every removal, and the containers of options that are no longer selected
    /// go too.
    @Test
    func answersAreRemovedInOneChangeWithoutExpressions() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "gate", title: "", kind: .boolean),
                    .init(id: "first", title: "", kind: .freeText(.init()), enabledCondition: .responseValueComparison(
                        taskId: "gate", operator: .equal, value: .bool(true)
                    )),
                    .init(id: "second", title: "", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "first")),
                    .init(id: "rounds", title: "", kind: .choice(.init(
                        options: [.init(id: "a", title: "A"), .init(id: "b", title: "B")],
                        allowsMultipleSelection: false,
                        followUpTasks: [.init(id: "played", title: "", kind: .boolean)]
                    )))
                ])
            ]
        )
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["gate"] = .init(value: .bool(false))
        responses.responses["first"] = .init(value: .string("First"))
        responses.responses["second"] = .init(value: .string("Second"))
        responses.responses["rounds"] = .init(value: .choice(.init(selectedOptions: ["a"])))
        responses.view(appending: .init().appending(taskId: "rounds").appending(choiceOption: "a")).responses["played"] = .init(value: .bool(true))
        responses.responses["rounds"].value = .choice(.init(selectedOptions: ["b"]))
        let evaluations = responses.enablementCache.evaluationCount
        responses.purgeResponsesToDisabledTasks()
        #expect(responses.enablementCache.evaluationCount - evaluations == 1)
        #expect(responses.responses["first"].value == .none)
        // An answer of a disabled question counts as absent, so the question it enables is disabled as well.
        #expect(responses.responses["second"].value == .none)
        #expect(responses.responses["rounds"].nestedResponses.isEmpty)
        #expect(responses.responses["rounds"].value == .choice(.init(selectedOptions: ["b"])))
    }

    // MARK: Completed export

    /// The completed export evaluates the response it builds: here `authored` and the status enable a group around a
    /// question whose enablement is unknown, which the export refuses. In progress, nothing enables the group.
    @Test(arguments: ["%resource.authored.exists()", "%resource.status != 'in-progress'"])
    func theCompletedExportEvaluatesTheResponseItBuilds(expression: String) throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("day", "date", adding: ["initial": [["valueDate": "2026-08"]]]),
            Self.item("group", "group", adding: Self.expression(expression).merging([
                // A month has no order relative to a day of it.
                "item": [Self.item("target", "string", adding: Self.when("day", "<", "answerDate", "2026-08-15"))]
            ]) { $1 })
        ]))
        #expect(responses.firstUndecidedItem() == nil)
        #expect(try !responses.shouldEnable(task: Self.task("target", in: responses)))
        _ = try Self.export(responses, status: .inProgress)
        #expect(throws: FHIRResponseConversionError.self) {
            try Self.export(responses)
        }
        #expect(throws: FHIRResponseConversionError.self) {
            try Self.export(responses, status: .amended)
        }
    }

    // MARK: Placement

    /// A question beneath an attachment question occurs beneath each attachment; the form stores it beneath the first.
    @Test
    func aNestedQuestionOccursBeneathEachAttachment() throws {
        let responses = QuestionnaireResponses(questionnaire: try Self.questionnaire([
            Self.item("files", "attachment", adding: ["repeats": true, "item": [Self.item("caption", "string")]]),
            Self.item("captioned", "boolean", adding: Self.when("caption", "exists", "answerBoolean", true))
        ]))
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        let attachments = try ["first.txt", "second.txt"].map { name in
            let url = directory.appending(path: name)
            try Data(name.utf8).write(to: url)
            return try QuestionnaireResponses.CollectedAttachment(url: url)
        }
        responses.responses["files"] = .init(value: .attachments(attachments))
        responses.responses["caption"] = .init(value: .string("Caption"))
        let evaluation = responses.evaluateEnablement()
        let form = responses.enablementRules
        let captions = evaluation.items.indices.filter { form.items[evaluation.items[$0]].id == "caption" }
        #expect(captions.count == 2)
        #expect(captions.map { evaluation.states[$0] } == [.enabled, .enabled])
        #expect(captions.map { evaluation.storage[$0] != nil } == [true, false])
        // The condition reads the nearest preceding caption, beneath the second attachment, which has no answer.
        #expect(try !responses.shouldEnable(task: Self.task("captioned", in: responses)))
    }

    // MARK: Pages

    /// A page keeps its own condition: its tasks state none of it, and the export states it on the page's group.
    @Test
    func aPageKeepsItsCondition() throws {
        let gate = GroveQuestionnaire.Questionnaire.Condition.responseValueComparison(taskId: "gate", operator: .equal, value: .bool(true))
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "pages",
                url: URL(string: "https://example.org/Questionnaire/pages"),
                version: "1.0.0",
                language: "en-US",
                title: "",
                explainer: ""
            ),
            sections: [
                .init(id: "first", tasks: [.init(id: "gate", title: "Gate", kind: .boolean)]),
                .init(id: "second", enabledCondition: gate, tasks: [.init(id: "inside", title: "Inside", kind: .boolean)])
            ]
        )
        let page = try #require(questionnaire.sections.last)
        #expect(page.fhirGroupId == "second")
        #expect(page.tasks.first?.enabledCondition == GroveQuestionnaire.Questionnaire.Condition.none)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        let inside = try Self.task("inside", in: responses)
        #expect(!responses.shouldEnable(task: inside))
        responses.responses["gate"] = .init(value: .bool(true))
        #expect(responses.shouldEnable(task: inside))
        let exported = try ModelsR4.Questionnaire(questionnaire)
        let group = try #require(exported.item?.last)
        #expect(group.linkId.value?.string == "second")
        #expect(group.type.value == .group)
        #expect(group.enableWhen?.first?.question.value?.string == "gate")
        #expect(group.item?.first?.enableWhen == nil)
        let imported = try GroveQuestionnaire.Questionnaire(exported, clock: questionnaireResponseTestClock)
        #expect(imported.sections.last?.enabledCondition == gate)
        #expect(imported.sections.last?.tasks.first?.enabledCondition == GroveQuestionnaire.Questionnaire.Condition.none)
    }
}
