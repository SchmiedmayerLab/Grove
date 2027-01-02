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
        var isChildAnswered = true
        let expected: [String]
    }

    private static let enableWhenExpression = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
    private static var open: JSONObject { ["question": "day", "operator": "=", "answerDate": "2026"] }
    private static var closed: JSONObject { ["question": "day", "operator": "=", "answerDate": "2020-01-01"] }
    private static var met: JSONObject { ["question": "day", "operator": "=", "answerDate": "2026-08-15"] }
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
        ReportCase(
            testDescription: "unknown group present, child present without an answer",
            group: "open",
            isGroupPresent: true,
            isChildPresent: true,
            isChildAnswered: false,
            expected: ["enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item[1].item"]
        ),
        ReportCase(
            testDescription: "enabled group present, child present without an answer",
            group: "met",
            isGroupPresent: true,
            isChildPresent: true,
            isChildAnswered: false,
            expected: ["requiredItem QuestionnaireResponse.item[1].item[0]"]
        ),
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
        evaluatesExpressions: Bool = true,
        including extra: Set<ValidationIssue.Code> = [],
        extensions: [JSONObject] = []
    ) throws -> [String] {
        let questionnaire = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/enablement", "version": "1.0.0",
            "status": "active", "language": "en-US", "item": items, "extension": extensions
        ] as JSONObject))
        let response = try JSONDecoder().decode(ModelsR4.QuestionnaireResponse.self, from: JSONSerialization.data(withJSONObject: [
            "resourceType": "QuestionnaireResponse", "status": status, "language": "en-US", "authored": "2026-08-29T16:00:00Z",
            "questionnaire": "https://example.org/Questionnaire/enablement|1.0.0", "item": answers
        ] as JSONObject))
        let evaluator = evaluatesExpressions ? try PairExpressionEvaluator.fhirPath(questionnaire: questionnaire, response: response) : nil
        let codes: Set<ValidationIssue.Code> = extra.union([
            .itemDisabled, .requiredItem, .enableWhenEvaluation, .expressionEvaluation, .expressionEngineRequired
        ])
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

    /// An expression reads an answer whose fraction has only zeros as the whole second, since FHIRPath takes the seconds
    /// and their fraction as one value.
    @Test(arguments: [
        ("time", "valueTime", "12:00:00.000", "@T12:00:00"),
        ("dateTime", "valueDateTime", "2026-08-29T18:00:00.000+02:00", "@2026-08-29T16:00:00Z")
    ])
    func anExpressionReadsAFractionOfZerosAsTheWholeSecond(type: String, key: String, value: String, literal: String) throws {
        let items = [
            Self.item("moment", type),
            Self.item("note", "string", adding: Self.expression("%resource.item.where(linkId = 'moment').answer.value = \(literal)"))
        ]
        let answers: [JSONObject] = [["linkId": "moment", "answer": [[key: value]]], ["linkId": "note", "answer": [["valueString": "text"]]]]
        #expect(try Self.issues(items, answers: answers).isEmpty)
    }

    /// A boolean element with extensions and no value is no boolean.
    @Test
    func aBooleanElementWithoutValueLeavesTheEnablementUnknown() throws {
        let absent: JSONObject = ["extension": [["url": "http://hl7.org/fhir/StructureDefinition/data-absent-reason", "valueCode": "unknown"]]]
        let items = [Self.item("note", "string", adding: Self.expression("%qitem.required").merging(["_required": absent]) { $1 })]
        let answers: [JSONObject] = [["linkId": "note", "answer": [["valueString": "text"]]]]
        #expect(try Self.issues(items, answers: answers).sorted() == [
            "enableWhenEvaluation QuestionnaireResponse.item", "expressionEvaluation QuestionnaireResponse.item"
        ])
    }

    /// Only an enableWhenExpression reads a primitive element without a value as present; a target constraint reads values
    /// only, also through the same questionnaire-level variable.
    @Test
    func onlyEnablementReadsPrimitivesWithoutValue() throws {
        let absent: JSONObject = ["extension": [["url": "http://hl7.org/fhir/StructureDefinition/data-absent-reason", "valueCode": "unknown"]]]
        let fhirPath = { (expression: String) -> JSONObject in ["language": "text/fhirpath", "expression": expression] }
        let constraint: JSONObject = [
            "url": "http://hl7.org/fhir/StructureDefinition/targetConstraint",
            "extension": [
                ["url": "key", "valueId": "required"],
                ["url": "severity", "valueCode": "error"],
                ["url": "human", "valueString": "Required is present"],
                ["url": "expression", "valueExpression": fhirPath("%isRequired")]
            ] as [JSONObject]
        ]
        let variable: JSONObject = [
            "url": "http://hl7.org/fhir/StructureDefinition/variable",
            "valueExpression": ["name": "isRequired", "language": "text/fhirpath", "expression": "%questionnaire.item.where(linkId = 'note').required.exists()"]
        ]
        var note = Self.item("note", "string", adding: Self.expression("%isRequired").merging(["_required": absent]) { $1 })
        note["extension"] = (note["extension"] as? [JSONObject] ?? []) + [constraint]
        let answers: [JSONObject] = [["linkId": "note", "answer": [["valueString": "text"]]]]
        let issues = try Self.issues([note], answers: answers, including: [.targetConstraint], extensions: [variable])
        #expect(issues.count == 1)
        #expect(issues.allSatisfy { $0.hasPrefix("targetConstraint ") })
    }

    /// An item with `enableWhen` and an `enableWhenExpression` is decided by its expression, so without an engine its
    /// enablement is unknown, also in a response in progress.
    @Test
    func anItemWithBothKindsOfConditionWaitsForItsExpression() throws {
        let note = Self.item("note", "string", adding: Self.expression("true").merging([
            "enableWhen": [["question": "flag", "operator": "=", "answerBoolean": true]]
        ]) { $1 })
        let answers: [JSONObject] = [
            ["linkId": "flag", "answer": [["valueBoolean": false]]], ["linkId": "note", "answer": [["valueString": "text"]]]
        ]
        let issues = try Self.issues(
            [Self.item("flag", "boolean"), note],
            answers: answers,
            status: "in-progress",
            evaluatesExpressions: false,
            including: [.expressionShape]
        )
        #expect(issues == ["expressionShape Questionnaire.item[1]"])
    }

    /// Items inside a further instance of a group that does not repeat have no occurrence, so their expression is not
    /// evaluated there.
    @Test
    func expressionsInsideARepeatedInstanceAreNotEvaluated() throws {
        let group = Self.item("group", "group", adding: ["item": [Self.item("note", "string", adding: Self.expression("1"))]])
        let instance: JSONObject = ["linkId": "group", "item": [["linkId": "note", "answer": [["valueString": "text"]]]]]
        #expect(try Self.issues([group], answers: [instance, instance]).sorted() == [
            "enableWhenEvaluation QuestionnaireResponse.item[0].item", "expressionEvaluation QuestionnaireResponse.item[0].item"
        ])
    }

    /// A question encloses the items beneath its answers as a group encloses its items.
    @Test(arguments: [
        ("closed", false, ["itemDisabled QuestionnaireResponse.item[1]"]),
        ("closed", true, ["itemDisabled QuestionnaireResponse.item[1]", "itemDisabled QuestionnaireResponse.item[1].answer[0].item[0]"]),
        ("open", false, ["enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item[1].answer[0].item"])
    ])
    func aQuestionEnclosesLikeAGroup(condition: String, isChildPresent: Bool, expected: [String]) throws {
        let child = Self.item("child", "string", adding: ["required": true])
        let parent = Self.item("parent", "integer", adding: ["enableWhen": [condition == "open" ? Self.open : Self.closed], "item": [child]])
        var answer: JSONObject = ["valueInteger": 1]
        if isChildPresent {
            answer["item"] = [["linkId": "child", "answer": [["valueString": "text"]]]]
        }
        let answers: [JSONObject] = [Self.day, ["linkId": "parent", "answer": [answer]]]
        #expect(try Self.issues([Self.item("day", "date"), parent], answers: answers).sorted() == expected)
    }

    /// A display beneath a question is shown with it before it has an answer, so the display's failing expression is
    /// reported beneath a question that is omitted or has no answer.
    @Test(arguments: [false, true])
    func aDisplayBeneathAnUnansweredQuestionIsEvaluated(isParentPresent: Bool) throws {
        let help = Self.item("help", "display", adding: Self.expression("1"))
        let parent = Self.item("parent", "boolean", adding: ["item": [help]])
        let container = isParentPresent ? "QuestionnaireResponse.item[0].answer.item" : "QuestionnaireResponse.item.parent.answer.item"
        let answers: [JSONObject] = isParentPresent ? [["linkId": "parent"]] : []
        #expect(try Self.issues([parent], answers: answers).sorted() == ["enableWhenEvaluation \(container)", "expressionEvaluation \(container)"])
        #expect(try Self.issues([parent], answers: answers, status: "in-progress") == ["expressionEvaluation \(container)"])
    }

    /// A failing expression beneath an omitted group that is not disabled is reported in a response in progress too.
    @Test
    func aFailingExpressionBeneathAnOmittedGroupIsReportedInProgress() throws {
        let group = Self.item("group", "group", adding: ["item": [Self.item("note", "string", adding: Self.expression("1"))]])
        #expect(try Self.issues([group], answers: [], status: "in-progress") == ["expressionEvaluation QuestionnaireResponse.item.group.item"])
    }

    /// An integer overflow in an expression is a failure, which leaves the enablement unknown, instead of a crash; a
    /// primitive without a value counts as one element in `count()` and exists.
    @Test(arguments: [
        "((%qitem.required.count() * 1000000000) * 1000000000) * 10 > 0",
        "iif(%qitem.required.exists(), @2026-01-01 + 2000000000000000000 weeks > @2026-01-01, false)"
    ])
    func anOverflowingExpressionFails(expression: String) throws {
        let absent: JSONObject = ["extension": [["url": "http://hl7.org/fhir/StructureDefinition/data-absent-reason", "valueCode": "unknown"]]]
        let items = [Self.item("note", "string", adding: Self.expression(expression).merging(["_required": absent]) { $1 })]
        let answers: [JSONObject] = [["linkId": "note", "answer": [["valueString": "text"]]]]
        #expect(try Self.issues(items, answers: answers).sorted() == [
            "enableWhenEvaluation QuestionnaireResponse.item", "expressionEvaluation QuestionnaireResponse.item"
        ])
    }

    /// Beneath an omitted question whose enablement is unknown, a display with an unknown condition of its own is
    /// undecidable too.
    @Test
    func aDisplayWithAnOpenConditionBeneathAnUnknownQuestionIsUndecidable() throws {
        let help = Self.item("help", "display", adding: ["enableWhen": [Self.open]])
        let parent = Self.item("parent", "boolean", adding: ["enableWhen": [Self.open], "item": [help]])
        #expect(try Self.issues([Self.item("day", "date"), parent], answers: [Self.day]).sorted() == [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item.parent.answer.item"
        ])
    }

    /// A display beneath an unanswered question is never reported as missing, as before.
    @Test(arguments: [false, true])
    func aRequiredDisplayBeneathAnUnansweredQuestionIsNotMissing(isParentPresent: Bool) throws {
        let parent = Self.item("parent", "boolean", adding: ["item": [Self.item("help", "display", adding: ["required": true])]])
        #expect(try Self.issues([parent], answers: isParentPresent ? [["linkId": "parent"]] : []).isEmpty)
    }

    /// Beneath an unanswered question whose enablement is unknown, only the question is reported; an unconditional
    /// display is not.
    @Test(arguments: [false, true])
    func aRequiredDisplayBeneathAnUnknownUnansweredQuestionIsNotReported(isParentPresent: Bool) throws {
        let help = Self.item("help", "display", adding: ["required": true])
        let parent = Self.item("parent", "boolean", adding: Self.expression("1 | 2").merging(["item": [help]]) { $1 })
        #expect(
            try Self.issues([parent], answers: isParentPresent ? [["linkId": "parent"]] : []).sorted()
                == ["enableWhenEvaluation QuestionnaireResponse.item", "expressionEvaluation QuestionnaireResponse.item"]
        )
    }

    /// A variable that takes the name `resource` binds it for its item only; another item's `%resource` still reads the
    /// response, whichever is evaluated first.
    @Test(arguments: [false, true])
    func aVariableNamedResourceStaysWithItsItem(isReversed: Bool) throws {
        let absent: JSONObject = ["extension": [["url": "http://hl7.org/fhir/StructureDefinition/data-absent-reason", "valueCode": "unknown"]]]
        let variable: JSONObject = [
            "url": "http://hl7.org/fhir/StructureDefinition/variable",
            "valueExpression": ["name": "resource", "language": "text/fhirpath", "expression": "%qitem.required"]
        ]
        var first = Self.item("a", "string", adding: Self.expression("%resource.descendants().count() >= 0").merging(["_required": absent]) { $1 })
        first["extension"] = (first["extension"] as? [JSONObject] ?? []) + [variable]
        let second = Self.item(
            "b",
            "string",
            adding: Self.expression("%resource.descendants().where(url = 'http://hl7.org/fhir/StructureDefinition/data-absent-reason').exists()")
        )
        let items = isReversed ? [second, first] : [first, second]
        let answers = items.map { item -> JSONObject in ["linkId": item["linkId"] ?? "", "answer": [["valueString": "text"]]] }
        #expect(try Self.issues(items, answers: answers) == ["itemDisabled QuestionnaireResponse.item[\(isReversed ? 0 : 1)]"])
    }

    /// A variable named `resource`, which the Questionnaire must not declare, binds it for the enablement expression of its
    /// item only, so a later target constraint's `%resource` reads the response (S1 I).
    @Test(arguments: [("b", false), ("c", true)])
    func aVariableNamedResourceLeavesTargetConstraintsWithTheResponse(target: String, isViolated: Bool) throws {
        let variable: JSONObject = [
            "url": "http://hl7.org/fhir/StructureDefinition/variable",
            "valueExpression": ["name": "resource", "language": "text/fhirpath", "expression": "%qitem"]
        ]
        var first = Self.item("a", "string", adding: Self.expression("%resource.descendants().count() >= 0"))
        first["extension"] = (first["extension"] as? [JSONObject] ?? []) + [variable]
        let constraint: JSONObject = [
            "url": "http://hl7.org/fhir/StructureDefinition/targetConstraint",
            "extension": [
                ["url": "key", "valueId": "b-present"],
                ["url": "severity", "valueCode": "error"],
                ["url": "human", "valueString": "b is present"],
                [
                    "url": "expression",
                    "valueExpression": ["language": "text/fhirpath", "expression": "%resource.descendants().where(linkId = '\(target)').exists()"]
                ]
            ] as [JSONObject]
        ]
        let second = Self.item("b", "string", adding: ["extension": [constraint]])
        let answers = ["a", "b"].map { linkID -> JSONObject in ["linkId": linkID, "answer": [["valueString": "text"]]] }
        let issues = try Self.issues([first, second], answers: answers, including: [.expressionShape, .targetConstraint])
        #expect(issues.first == "expressionShape Questionnaire.item[0].extension[1].valueExpression.name")
        #expect(issues.dropFirst().map { $0.hasPrefix("targetConstraint ") } == (isViolated ? [true] : []))
    }

    /// Expressions that differ only in canonically equivalent characters are parsed separately, whichever comes first:
    /// the Kelvin sign does not match `^K$`.
    @Test(arguments: [false, true])
    func canonicallyEquivalentExpressionsStaySeparate(isReversed: Bool) throws {
        let ascii = Self.item("ascii", "string", adding: Self.expression("'K'.matches('^K$')"))
        let kelvin = Self.item("kelvin", "string", adding: Self.expression("'\u{212A}'.matches('^K$')"))
        let items = isReversed ? [kelvin, ascii] : [ascii, kelvin]
        let answers = items.map { item -> JSONObject in ["linkId": item["linkId"] ?? "", "answer": [["valueString": "text"]]] }
        #expect(try Self.issues(items, answers: answers) == ["itemDisabled QuestionnaireResponse.item[\(isReversed ? 0 : 1)]"])
    }

    /// Two sibling definitions with the same linkId both read the response's item and are evaluated separately, so the
    /// conditional one reports the item disabled.
    @Test
    func siblingDefinitionsWithOneLinkIDAreSeparate() throws {
        let items = [
            Self.item("flag", "boolean"),
            Self.item("q", "string", adding: ["enableWhen": [["question": "flag", "operator": "=", "answerBoolean": true]]]),
            Self.item("q", "string")
        ]
        let answers: [JSONObject] = [["linkId": "flag", "answer": [["valueBoolean": false]]], ["linkId": "q", "answer": [["valueString": "text"]]]]
        #expect(try Self.issues(items, answers: answers, evaluatesExpressions: false) == ["itemDisabled QuestionnaireResponse.item[1]"])
    }

    /// An empty result disables the item in a response in progress as well.
    @Test
    func anEmptyResultDisablesInProgress() throws {
        let items = [Self.item("note", "string", adding: Self.expression("%resource.item.where(linkId = 'none').answer.value"))]
        let answers: [JSONObject] = [["linkId": "note", "answer": [["valueString": "text"]]]]
        #expect(try Self.issues(items, answers: answers, status: "in-progress") == ["itemDisabled QuestionnaireResponse.item[0]"])
    }

    /// An extension without an expression text leaves the enablement unknown; its shape is reported as well.
    @Test
    func anExpressionWithoutTextLeavesTheEnablementUnknown() throws {
        let malformed: JSONObject = ["extension": [["url": Self.enableWhenExpression, "valueExpression": ["language": "text/fhirpath"]]]]
        let items = [Self.item("note", "string", adding: malformed.merging(["required": true]) { $1 })]
        for evaluatesExpressions in [false, true] {
            #expect(try Self.issues(items, answers: [], evaluatesExpressions: evaluatesExpressions, including: [.expressionShape]).sorted() == [
                "enableWhenEvaluation QuestionnaireResponse.item", "expressionShape Questionnaire.item[0].extension[0]"
            ])
        }
    }

    /// A failing expression is reported for a response in progress as well, which leaves open what is undecidable.
    @Test
    func aFailingExpressionIsReportedInProgress() throws {
        let items = [Self.item("note", "string", adding: Self.expression("1"))]
        let answers: [JSONObject] = [["linkId": "note", "answer": [["valueString": "text"]]]]
        #expect(try Self.issues(items, answers: answers, status: "in-progress") == ["expressionEvaluation QuestionnaireResponse.item"])
    }

    /// An item whose enablement depends on itself is undecidable, also when its expression gives true.
    @Test
    func anExpressionInADependencyCycleIsUndecidable() throws {
        let note = Self.item("note", "string", adding: Self.expression("true"))
        let group = Self.item("group", "group", adding: ["enableWhen": [["question": "note", "operator": "exists", "answerBoolean": true]], "item": [note]])
        let answered: JSONObject = ["linkId": "note", "answer": [["valueString": "text"]]]
        #expect(try Self.issues([group], answers: [["linkId": "group", "item": [answered]]]) == [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item[0].item"
        ])
        let first = Self.item("first", "string", adding: Self.expression("true").merging([
            "enableWhen": [["question": "second", "operator": "exists", "answerBoolean": true]]
        ]) { $1 })
        let second = Self.item("second", "string", adding: ["enableWhen": [["question": "first", "operator": "exists", "answerBoolean": true]]])
        let answers: [JSONObject] = [
            ["linkId": "first", "answer": [["valueString": "a"]]], ["linkId": "second", "answer": [["valueString": "b"]]]
        ]
        #expect(try Self.issues([first, second], answers: answers, including: [.expressionShape]).sorted() == [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item",
            "expressionShape Questionnaire.item[0]"
        ])
    }

    /// The expression of an item in a dependency cycle still runs, so that its failure is reported; the cycle decides.
    @Test
    func anExpressionInADependencyCycleReportsItsFailure() throws {
        func issues(_ expression: String, status: String = "completed", evaluatesExpressions: Bool = true) throws -> [String] {
            let note = Self.item("note", "string", adding: Self.expression(expression))
            let group = Self.item("group", "group", adding: ["enableWhen": [["question": "note", "operator": "exists", "answerBoolean": true]], "item": [note]])
            let answered: JSONObject = ["linkId": "note", "answer": [["valueString": "text"]]]
            let issues = try Self.issues(
                [group],
                answers: [["linkId": "group", "item": [answered]]],
                status: status,
                evaluatesExpressions: evaluatesExpressions
            )
            return issues.sorted()
        }
        #expect(try issues("1") == [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item[0].item",
            "expressionEvaluation QuestionnaireResponse.item[0].item"
        ])
        #expect(try issues("1", status: "in-progress") == ["expressionEvaluation QuestionnaireResponse.item[0].item"])
        #expect(try issues("true", evaluatesExpressions: false) == [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item[0].item",
            "expressionEngineRequired QuestionnaireResponse.item[0].item"
        ])
    }

    /// A duplicate of a required question beneath a group whose enablement is unknown leaves open whether its answer is
    /// missing, as the first instance does.
    @Test
    func anUnansweredDuplicateBeneathAnUnknownGroupIsUndecidable() throws {
        let child = Self.item("q", "string", adding: ["required": true])
        let group = Self.item("group", "group", adding: ["enableWhen": [Self.open], "item": [child]])
        let answered: JSONObject = ["linkId": "q", "answer": [["valueString": "a"]]]
        let answers: [JSONObject] = [["linkId": "group", "item": [answered, ["linkId": "q"]]]]
        #expect(try Self.issues([Self.item("day", "date"), group], answers: [Self.day] + answers) == [
            "enableWhenEvaluation QuestionnaireResponse.item", "enableWhenEvaluation QuestionnaireResponse.item[1].item"
        ])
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
        let condition = ["open": Self.open, "met": Self.met][testCase.group] ?? Self.closed
        let child = Self.item("child", "string", adding: ["required": true])
        let items = [Self.item("day", "date"), Self.item("group", "group", adding: ["enableWhen": [condition], "item": [child]])]
        let answered: JSONObject = ["linkId": "child"].merging(testCase.isChildAnswered ? ["answer": [["valueString": "text"]]] : [:]) { $1 }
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

    /// Each counted answer holds its own instances of the items beneath it, so a required one is missing beneath the second.
    @Test
    func aRequiredItemIsMissingBeneathTheSecondAnswer() throws {
        let note = Self.item("note", "string", adding: ["required": true])
        let items = [Self.item("file", "attachment", adding: ["repeats": true, "item": [note]])]
        let attachment: JSONObject = ["contentType": "text/plain", "data": "aGVsbG8="]
        let first: JSONObject = ["valueAttachment": attachment, "item": [["linkId": "note", "answer": [["valueString": "text"]]]]]
        let answers: [JSONObject] = [["linkId": "file", "answer": [first, ["valueAttachment": attachment]]]]
        #expect(try Self.issues(items, answers: answers) == ["requiredItem QuestionnaireResponse.item[0].answer[1].item"])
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
        #expect(occurrences(steps: count).limit == .steps)
    }

    /// Conditions that cannot be evaluated are steps as well, also beneath a disabled question that skips them.
    @Test
    func everyConditionIsAStep() throws {
        let count = 1_000
        let unknown: JSONObject = ["question": "none", "operator": "=", "answerInteger": 1]
        let child = Self.item("child", "string", adding: ["enableWhen": Array(repeating: unknown, count: count), "enableBehavior": "all"])
        let pick = Self.item("pick", "integer", adding: ["repeats": true, "enableWhen": [Self.closed], "item": [child]])
        let rules = PairEnableWhenRules(definitions: [Self.item("day", "date"), pick])
        let response: [JSONObject] = [Self.day, ["linkId": "pick", "answer": (0..<count).map { ["valueInteger": $0] }]]
        func occurrences(steps: Int) -> PairOccurrences {
            PairOccurrences(rules: rules.compiled, layout: PairLayout(rules), response: response, budget: .init(steps: steps), expression: nil)
        }
        let evaluated = occurrences(steps: 10 * count * count)
        #expect(evaluated.limit == nil)
        #expect(evaluated.reasons.count == count + 2)
        #expect(evaluated.reasons.dropFirst(2).allSatisfy { $0 == .ancestorDisabled })
        #expect(occurrences(steps: count * count / 2).limit == .steps)
    }

    /// Each further condition costs steps in each occurrence: its node while the dependencies are gathered and while it
    /// is evaluated, finding its source twice, each starting with reading the occurrence, looking at whether the source is evaluated, reading the source's state and
    /// the kept comparison, and reading its outcome for `all`. Finding an enclosing source is one step beyond reading the
    /// occurrence; finding a source elsewhere is four: the enclosing item, fetching the source item's occurrences, searching them, and reading the one
    /// found. The occurrences share one source, so the source's answers are read once, when the comparison is first made.
    @Test(arguments: [(enclosing: true, steps: 10), (enclosing: false, steps: 16)])
    func everyLookupIsAStep(enclosing: Bool, steps: Int) throws {
        let count = 1_000
        let question = enclosing ? "pick" : "flag"
        let exists: JSONObject = ["question": question, "operator": "exists", "answerBoolean": true]
        let response: [JSONObject] = [
            ["linkId": "flag", "answer": [["valueBoolean": true]]],
            ["linkId": "pick", "answer": (0..<count).map { ["valueInteger": $0] }]
        ]
        /// The fewest steps that evaluate the response when the child has `conditions` conditions.
        func fewestSteps(conditions: Int) -> Int {
            let child = Self.item("child", "string", adding: ["enableWhen": Array(repeating: exists, count: conditions), "enableBehavior": "all"])
            let rules = PairEnableWhenRules(definitions: [
                Self.item("flag", "boolean"),
                Self.item("pick", "integer", adding: ["repeats": true, "item": [child]])
            ])
            var range = 1...(100 * conditions * count)
            while range.lowerBound < range.upperBound {
                let middle = (range.lowerBound + range.upperBound) / 2
                let occurrences = PairOccurrences(
                    rules: rules.compiled,
                    layout: PairLayout(rules),
                    response: response,
                    budget: .init(steps: middle),
                    expression: nil
                )
                range = occurrences.limit == nil ? range.lowerBound...middle : (middle + 1)...range.upperBound
            }
            return range.lowerBound
        }
        #expect(fewestSteps(conditions: 21) - fewestSteps(conditions: 20) == steps * count + 1)
    }

    /// An `=` stops at the first answer that equals the value, so it is one step for it.
    @Test
    func aComparisonStopsAtTheDecidingAnswer() throws {
        let count = 10_000
        let equal: JSONObject = ["question": "pick", "operator": "=", "answerInteger": 0]
        let rules = PairEnableWhenRules(definitions: [
            Self.item("pick", "integer", adding: ["repeats": true]),
            Self.item("other", "string", adding: ["enableWhen": Array(repeating: equal, count: 201), "enableBehavior": "all"])
        ])
        let response: [JSONObject] = [["linkId": "pick", "answer": (0..<count).map { ["valueInteger": $0] }]]
        let evaluated = PairOccurrences(rules: rules.compiled, layout: PairLayout(rules), response: response, budget: .init(steps: 20 * count), expression: nil)
        #expect(evaluated.reasons == [.unconditional, .conditionsMet])
    }

    /// `exists` only asks whether there is an answer, so it is one step however many answers there are.
    @Test
    func existsIsOneStep() throws {
        let count = 10_000
        let exists: JSONObject = ["question": "pick", "operator": "exists", "answerBoolean": true]
        let rules = PairEnableWhenRules(definitions: [
            Self.item("pick", "integer", adding: ["repeats": true]),
            Self.item("other", "string", adding: ["enableWhen": Array(repeating: exists, count: 201), "enableBehavior": "all"])
        ])
        let response: [JSONObject] = [["linkId": "pick", "answer": (0..<count).map { ["valueInteger": $0] }]]
        let evaluated = PairOccurrences(
            rules: rules.compiled,
            layout: PairLayout(rules),
            response: response,
            budget: .init(steps: 20 * count),
            expression: nil
        )
        #expect(evaluated.reasons == [.unconditional, .conditionsMet])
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
            paths.append(path() ?? "")
            return .value(true)
        }
        #expect(evaluated.reasons == Array(repeating: .conditionsMet, count: 4))
        #expect(paths == [
            "QuestionnaireResponse.item.group", "QuestionnaireResponse.item[0].item.child", "QuestionnaireResponse.item[1].item.child"
        ])
    }
}
