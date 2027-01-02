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
@testable import GroveQuestionnaireUI
import ModelsR4
import Testing


/// The sheet names the item whose enablement cannot be decided, also when no page is shown.
@Suite
struct UndecidedEnablementSheetTests {
    /// An engine for `checked`, which is asked while `B` is answered, and whose expression fails once `B` is gone, or, if
    /// `changesAnswers`, changes an answer the first time it is evaluated without `B`.
    private final class RemovalEngine: QuestionnaireExpressionEngine, @unchecked Sendable {
        let changesAnswers: Bool
        private var hasChanged = false

        init(changesAnswers: Bool) {
            self.changesAnswers = changesAnswers
        }

        func evaluateBoolean(
            _ expression: String,
            scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
            in responses: QuestionnaireResponses
        ) throws -> GroveQuestionnaire.Questionnaire.ExpressionBoolean {
            .false
        }

        func evaluateValue(
            _ expression: String,
            for task: GroveQuestionnaire.Questionnaire.Task,
            in responses: QuestionnaireResponses
        ) throws -> QuestionnaireResponses.Response.Value? {
            nil
        }

        func evaluateEnablement(
            _ expression: String,
            scope: GroveQuestionnaire.Questionnaire.ExpressionScope,
            in responses: QuestionnaireResponses
        ) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
            guard responses.responses["B"].value == .none else {
                return true
            }
            guard changesAnswers else {
                throw CancellationError()
            }
            if !hasChanged {
                hasChanged = true
                responses.responses["note"] = .init(value: .string("Changed"))
            }
            return true
        }
    }

    /// A custom value that writes one time.
    private struct WrittenTime: QuestionnaireResponses.CustomResponseValueProtocolWithFHIRSupport, @unchecked Sendable {
        var isEmpty: Bool {
            false
        }

        func toFHIR(for task: GroveQuestionnaire.Questionnaire.Task) throws -> [QuestionnaireResponseItemAnswer] {
            [QuestionnaireResponseItemAnswer(value: .time(FHIRPrimitive(FHIRTime("12:00:00"))))]
        }
    }

    /// A form with the question `only`, which has the expression, and, if `hasGatedQuestion`, the question `hidden`, which
    /// is disabled while `gate` has no answer.
    private static func responses(expression: String, hasGatedQuestion: Bool = false) throws -> QuestionnaireResponses {
        let url = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
        let only: [String: Any] = [
            "linkId": "only", "type": "boolean", "text": "Only question",
            "extension": [
                ["url": url, "valueExpression": ["language": "text/fhirpath", "expression": expression]] as [String: Any]
            ]
        ]
        let gated: [[String: Any]] = [
            ["linkId": "gate", "type": "boolean", "text": "Gate"],
            [
                "linkId": "hidden", "type": "string", "text": "Hidden",
                "enableWhen": [["question": "gate", "operator": "exists", "answerBoolean": true] as [String: Any]]
            ]
        ]
        let resource: [String: Any] = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/undecided", "version": "1.0.0",
            "status": "active", "language": "en-US",
            "item": [only] + (hasGatedQuestion ? gated : [])
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        return QuestionnaireResponses(questionnaire: try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock))
    }

    /// `B` and `D` are answered and disabled by their gate; `checked` has an expression.
    private static func removal(changesAnswers: Bool) -> QuestionnaireResponses {
        var questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "section", tasks: [
                    .init(id: "gate", title: "", kind: .boolean),
                    .init(id: "B", title: "B", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")),
                    .init(id: "checked", title: "Checked", kind: .boolean, enabledCondition: .expression("checked")),
                    .init(id: "D", title: "D", kind: .freeText(.init()), enabledCondition: .hasResponse(taskId: "gate")),
                    .init(id: "note", title: "Note", kind: .freeText(.init()))
                ])
            ]
        )
        questionnaire.expressionEngine = RemovalEngine(changesAnswers: changesAnswers)
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["B"] = .init(value: .string("B"))
        responses.responses["D"] = .init(value: .string("D"))
        return responses
    }

    /// The reason and explanation that submitting `responses` is refused with, or `nil` when they are submitted or fail
    /// otherwise.
    @MainActor
    private static func refusal(of responses: QuestionnaireResponses) -> (reason: UndecidedEnablementError.Reason, explanation: String?)? {
        do {
            try QuestionnaireSheet.prepare(.completed(responses), of: responses, in: "en-US")
            return nil
        } catch {
            return (error as? UndecidedEnablementError).map { ($0.reason, $0.errorDescription) }
        }
    }

    /// A form whose only item has an expression that fails shows no page and explains which item keeps it from completing;
    /// a form whose only item is disabled shows that it is empty.
    @Test
    @MainActor
    func aFormWithoutAPageNamesTheUndecidedItem() throws {
        let undecided = try Self.responses(expression: "%resource.item.notAFunction()")
        #expect(!undecided.rendersContent(in: try #require(undecided.questionnaire.sections.first)))
        guard case .undecided(let explanation) = QuestionnaireSheet.emptyContent(for: undecided, in: "en-US") else {
            Issue.record("An undecided form is shown as empty")
            return
        }
        #expect(explanation.contains("Only question"))
        let disabled = try Self.responses(expression: "false")
        #expect(!disabled.rendersContent(in: try #require(disabled.questionnaire.sections.first)))
        #expect(QuestionnaireSheet.emptyContent(for: disabled, in: "en-US") == .empty)
    }

    /// An item whose enablement cannot be decided keeps the responses from the result handler and keeps the answers, also
    /// the answer of a question that is disabled.
    @Test
    @MainActor
    func anUndecidedFormIsRefusedBeforeTheRemoval() throws {
        let responses = try Self.responses(expression: "%resource.item.notAFunction()", hasGatedQuestion: true)
        responses.responses["only"] = .init(value: .bool(true))
        responses.responses["hidden"] = .init(value: .string("Kept"))
        let explanation = try #require(QuestionnaireSheet.undecidedExplanation(for: responses, in: "en-US"))
        let refusal = Self.refusal(of: responses)
        #expect(refusal?.reason == .undecided)
        #expect(refusal?.explanation == explanation)
        #expect(responses.responses["only"].value == .bool(true))
        #expect(responses.responses["hidden"].value == .string("Kept"))
    }

    /// An item whose enablement becomes unknown once the answers of disabled questions are removed is refused after the
    /// removal.
    @Test
    @MainActor
    func anItemThatTheRemovalLeavesUndecidedIsRefused() throws {
        let responses = Self.removal(changesAnswers: false)
        #expect(responses.firstUndecidedItem() == nil)
        let refusal = Self.refusal(of: responses)
        #expect(responses.responses["B"].value == .none)
        #expect(responses.firstUndecidedItem()?.id == "checked")
        #expect(refusal?.reason == .undecided)
        #expect(refusal?.explanation == QuestionnaireSheet.undecidedExplanation(for: responses, in: "en-US"))
    }

    /// Answers that change while the removal evaluates them stop the removal, with `D` still answered, and the responses
    /// are refused, although an evaluation of the changed answers decides every item.
    @Test
    @MainActor
    func aRemovalThatTheAnswersInterruptIsRefused() throws {
        let responses = Self.removal(changesAnswers: true)
        #expect(responses.firstUndecidedItem() == nil)
        #expect(Self.refusal(of: responses)?.reason == .answersChanged)
        #expect(responses.responses["note"].value == .string("Changed"))
        #expect(responses.responses["D"].value == .string("D"))
        #expect(responses.firstUndecidedItem() == nil)
    }

    /// A hidden time question, which no section's validation checks, holding an answer FHIR cannot write, here restored
    /// from a draft, keeps the responses from the result handler, also digits of a fraction without any field; a whole
    /// leap second is submitted.
    @Test
    @MainActor
    func anAskedAnswerFHIRCannotWriteIsRefused() throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(id: "", url: nil, title: "", explainer: ""),
            sections: [
                .init(id: "visible", tasks: [.init(id: "seen", title: "Seen", kind: .boolean)]),
                .init(id: "private", tasks: [.init(id: "at", title: "At", kind: .dateTime(.init(style: .timeOnly)))], isHidden: true)
            ]
        )
        let leapSecond = DateComponents(hour: 23, minute: 59, second: 60)
        for (components, secondFraction, isRefused) in [(leapSecond, "5", true), (DateComponents(), "5", true), (leapSecond, "", false)] {
            let answered = QuestionnaireResponses(questionnaire: questionnaire)
            answered.responses["seen"] = .init(value: .bool(true))
            answered.responses["at"] = .init(value: .date(components, secondFraction: secondFraction))
            let responses = try QuestionnaireResponses(questionnaire: questionnaire, resuming: answered.draft())
            let refusal = Self.refusal(of: responses)
            #expect(refusal?.reason == (isRefused ? .unwritableAnswer : nil))
            #expect(refusal?.explanation == (isRefused ? "“At” holds a date or time that cannot be saved, so the questionnaire cannot be submitted." : nil))
            #expect(responses.responses["at"].value == .date(components, secondFraction: secondFraction))
        }
        // A custom value writes itself, and the export checks what it writes.
        let custom = QuestionnaireResponses(questionnaire: questionnaire)
        custom.responses["seen"] = .init(value: .bool(true))
        custom.responses["at"] = .init(value: .custom(WrittenTime()))
        #expect(custom.firstUnwritableItem() == nil)
        #expect(Self.refusal(of: custom) == nil)
    }
}
