//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
import ModelsR4
import Testing


/// How pair validation reports the enablement the shared evaluation gives.
struct PairEnablementTests {
    private typealias JSONObject = [String: Any]

    struct ReportCase: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// Whether the group's condition is `open` or `closed`.
        let group: String
        let isGroupPresent: Bool
        let isChildPresent: Bool
        let expected: [String]
    }

    private static let enableWhenExpression = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
    private static var open: JSONObject { ["question": "day", "operator": "=", "answerDate": "2026"] }
    private static var closed: JSONObject { ["question": "day", "operator": "=", "answerDate": "2020-01-01"] }
    private static var day: JSONObject { ["linkId": "day", "answer": [["valueDate": "2026-08-15"]]] }

    static let reportCases: [ReportCase] = [
        ReportCase(testDescription: "disabled group and child present", group: "closed", isGroupPresent: true, isChildPresent: true, expected: [
            "itemDisabled QuestionnaireResponse.item[1]", "itemDisabled QuestionnaireResponse.item[1].item[0]"
        ]),
        ReportCase(testDescription: "disabled group present, child omitted", group: "closed", isGroupPresent: true, isChildPresent: false, expected: [
            "itemDisabled QuestionnaireResponse.item[1]"
        ]),
        ReportCase(testDescription: "disabled group omitted", group: "closed", isGroupPresent: false, isChildPresent: false, expected: []),
        ReportCase(testDescription: "unknown group and child present", group: "open", isGroupPresent: true, isChildPresent: true, expected: [
            "enableWhenEvaluation QuestionnaireResponse.item"
        ]),
        ReportCase(testDescription: "unknown group present, child omitted", group: "open", isGroupPresent: true, isChildPresent: false, expected: [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item[1].item"
        ]),
        ReportCase(testDescription: "unknown group omitted", group: "open", isGroupPresent: false, isChildPresent: false, expected: [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item.group.item"
        ])
    ]

    private static func item(_ linkID: String, _ type: String, adding members: JSONObject = [:]) -> JSONObject {
        ["linkId": linkID, "type": type, "text": linkID].merging(members) { $1 }
    }

    private static func expression(_ expression: String) -> JSONObject {
        ["extension": [["url": enableWhenExpression, "valueExpression": ["language": "text/fhirpath", "expression": expression]]]]
    }

    /// The issues about enablement, as code and path.
    private static func issues(
        _ items: [JSONObject],
        answers: [JSONObject],
        status: String = "completed",
        evaluatesExpressions: Bool = true
    ) throws -> [String] {
        let questionnaire = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/enablement", "version": "1.0.0",
            "status": "active", "language": "en-US", "item": items
        ] as JSONObject))
        let response = try JSONDecoder().decode(ModelsR4.QuestionnaireResponse.self, from: JSONSerialization.data(withJSONObject: [
            "resourceType": "QuestionnaireResponse", "status": status, "language": "en-US", "authored": "2026-08-29T16:00:00Z",
            "questionnaire": "https://example.org/Questionnaire/enablement|1.0.0", "item": answers
        ] as JSONObject))
        let evaluator = evaluatesExpressions ? try PairExpressionEvaluator.fhirPath(questionnaire: questionnaire, response: response) : nil
        let codes: Set<ValidationIssue.Code> = [
            .itemDisabled, .requiredItem, .enableWhenEvaluation, .expressionEvaluation, .expressionEngineRequired
        ]
        return PairValidator(expressionEvaluator: evaluator).issues(questionnaire: questionnaire, response: response)
            .filter { codes.contains($0.code) }
            .map { "\($0.code) \($0.path)" }
    }

    // MARK: Expressions

    /// Exactly one true enables. Exactly one false or nothing disables. Every other result leaves the enablement unknown.
    @Test(arguments: [
        ("true", []),
        ("false", ["itemDisabled QuestionnaireResponse.item[0]"]),
        ("%resource.item.where(linkId = 'none').answer.value", ["itemDisabled QuestionnaireResponse.item[0]"]),
        ("1", ["enableWhenEvaluation QuestionnaireResponse.item", "expressionEvaluation QuestionnaireResponse.item"]),
        ("'false'", ["enableWhenEvaluation QuestionnaireResponse.item", "expressionEvaluation QuestionnaireResponse.item"]),
        ("true | false", ["enableWhenEvaluation QuestionnaireResponse.item", "expressionEvaluation QuestionnaireResponse.item"]),
        ("%resource.item", ["enableWhenEvaluation QuestionnaireResponse.item", "expressionEvaluation QuestionnaireResponse.item"]),
        ("%unknown", ["enableWhenEvaluation QuestionnaireResponse.item", "expressionEvaluation QuestionnaireResponse.item"])
    ] as [(String, [String])])
    func onlyOneBooleanDecides(expression: String, expected: [String]) throws {
        let items = [Self.item("note", "string", adding: Self.expression(expression))]
        let answers: [JSONObject] = [["linkId": "note", "answer": [["valueString": "text"]]]]
        #expect(try Self.issues(items, answers: answers).sorted() == expected)
    }

    @Test
    func withoutAnEngineTheEnablementIsUnknown() throws {
        let items = [Self.item("note", "string", adding: Self.expression("true"))]
        #expect(try Self.issues(items, answers: [], evaluatesExpressions: false).sorted() == [
            "enableWhenEvaluation QuestionnaireResponse.item", "expressionEngineRequired QuestionnaireResponse.item"
        ])
        #expect(try Self.issues(items, answers: [], status: "in-progress", evaluatesExpressions: false).isEmpty)
    }

    /// An item that something else disables stays disabled, also when its own expression fails.
    @Test
    func aFailingExpressionDoesNotMatterBeneathADisabledGroup() throws {
        let child = Self.item("child", "string", adding: Self.expression("1").merging(["required": true]) { $1 })
        let items = [Self.item("day", "date"), Self.item("group", "group", adding: ["enableWhen": [Self.closed], "item": [child]])]
        #expect(try Self.issues(items, answers: [Self.day]).isEmpty)
        let answered: JSONObject = ["linkId": "child", "answer": [["valueString": "text"]]]
        #expect(try Self.issues(items, answers: [Self.day, ["linkId": "group", "item": [answered]]]) == [
            "itemDisabled QuestionnaireResponse.item[1]", "itemDisabled QuestionnaireResponse.item[1].item[0]"
        ])
    }

    // MARK: Reports

    /// A required child of a group follows the group: disabled with it, and undecidable while the group is.
    @Test(arguments: reportCases)
    func aRequiredChildFollowsItsGroup(testCase: ReportCase) throws {
        let condition = testCase.group == "open" ? Self.open : Self.closed
        let child = Self.item("child", "string", adding: ["required": true])
        let items = [Self.item("day", "date"), Self.item("group", "group", adding: ["enableWhen": [condition], "item": [child]])]
        let answered: JSONObject = ["linkId": "child", "answer": [["valueString": "text"]]]
        let group: JSONObject = ["linkId": "group"].merging(testCase.isChildPresent ? ["item": [answered]] : [:]) { $1 }
        let answers = [Self.day] + (testCase.isGroupPresent ? [group] : [])
        #expect(try Self.issues(items, answers: answers) == testCase.expected)
    }

    /// An omitted group that may be enabled leaves open whether its child is, also when the child is optional.
    @Test
    func anOpenConditionBeneathAnOmittedUnknownGroupIsReported() throws {
        let child = Self.item("child", "string", adding: ["enableWhen": [Self.open]])
        let items = [Self.item("day", "date"), Self.item("group", "group", adding: ["enableWhen": [Self.open], "item": [child]])]
        #expect(try Self.issues(items, answers: [Self.day]) == [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item.group.item"
        ])
    }

    /// A disabled group disables its child, so the child's open condition does not matter.
    @Test
    func anOpenConditionBeneathADisabledGroupDoesNotMatter() throws {
        let child = Self.item("child", "string", adding: ["enableWhen": [Self.open]])
        let items = [Self.item("day", "date"), Self.item("group", "group", adding: ["enableWhen": [Self.closed], "item": [child]])]
        #expect(try Self.issues(items, answers: [Self.day]).isEmpty)
        let answered: JSONObject = ["linkId": "child", "answer": [["valueString": "text"]]]
        #expect(try Self.issues(items, answers: [Self.day, ["linkId": "group", "item": [answered]]]) == [
            "itemDisabled QuestionnaireResponse.item[1]", "itemDisabled QuestionnaireResponse.item[1].item[0]"
        ])
    }

    // MARK: Work

    /// Every item beneath the answers reads all of them, so the comparison is made once instead of once for each.
    @Test
    func manyAnswersAreComparedOnce() throws {
        let count = 50_000
        let child = Self.item("child", "string", adding: ["enableWhen": [["question": "pick", "operator": "=", "answerInteger": -1]]])
        let rules = PairEnableWhenRules(definitions: [Self.item("pick", "integer", adding: ["repeats": true, "item": [child]])])
        let answers: [JSONObject] = (0..<count).map { ["valueInteger": $0] }
        let response: [JSONObject] = [["linkId": "pick", "answer": answers]]
        func occurrences(steps: Int) -> PairOccurrences {
            PairOccurrences(
                rules: rules.compiled,
                layout: PairLayout(rules),
                response: response,
                budget: .init(steps: steps)
            ) { _, _ in .unavailable }
        }
        let evaluated = occurrences(steps: 30 * count)
        #expect(!evaluated.isTruncated)
        #expect(evaluated.reasons.dropFirst().allSatisfy { $0 == .conditionsNotMet })
        #expect(evaluated.reasons.count == count + 1)
        #expect(occurrences(steps: count).isTruncated)
    }

    /// The instances of a repeating group in one place share the expression of the group.
    @Test
    func anExpressionIsEvaluatedOncePerPlace() {
        let child = Self.item("child", "string", adding: Self.expression("true"))
        let rules = PairEnableWhenRules(definitions: [
            Self.item("group", "group", adding: Self.expression("true").merging(["repeats": true, "item": [child]]) { $1 })
        ])
        var paths: [String] = []
        let evaluated = PairOccurrences(
            rules: rules.compiled,
            layout: PairLayout(rules),
            response: [["linkId": "group"], ["linkId": "group"]] as [JSONObject]
        ) { _, path in
            paths.append(path)
            return .value(true)
        }
        #expect(evaluated.reasons == Array(repeating: .conditionsMet, count: 4))
        #expect(paths == [
            "QuestionnaireResponse.item.group", "QuestionnaireResponse.item[0].item.child", "QuestionnaireResponse.item[1].item.child"
        ])
    }
}
