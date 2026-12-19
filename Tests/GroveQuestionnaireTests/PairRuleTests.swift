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

// The parameterized corpus deliberately keeps JSON mutations adjacent to their expected
// rule families so it remains mechanically comparable with the IG's pair corpus.
// swiftlint:disable cyclomatic_complexity file_length function_body_length
// swiftlint:disable multiline_literal_brackets type_body_length


@Suite
struct GroveQuestionnaireFHIRPairRuleTests {
    private typealias JSONObject = [String: Any]

    enum AnswerRuleCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case minimumLength
        case maximumLength
        case decimalPlaces
        case minimumValue
        case maximumValue
        case minimumQuantity
        case maximumQuantity
        case unitOption
        case unresolvedUnitValueSet
        case attachmentMIMEType
        case attachmentSize
        case minimumOccurrence
        case maximumOccurrence
        case exclusiveOption

        var testDescription: String { rawValue }

        var expectedCode: ValidationIssue.Code {
            switch self {
            case .minimumLength, .maximumLength: .answerLength
            case .decimalPlaces: .answerDecimalPlaces
            case .minimumValue, .maximumValue: .answerValueBound
            case .minimumQuantity, .maximumQuantity: .answerQuantityBound
            case .unitOption: .answerUnit
            case .unresolvedUnitValueSet: .valueSetUnresolved
            case .attachmentMIMEType, .attachmentSize: .answerAttachment
            case .minimumOccurrence, .maximumOccurrence: .answerOccurrence
            case .exclusiveOption: .optionExclusive
            }
        }
    }

    enum ValueSetCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case member
        case nonmember
        case unresolved

        var testDescription: String { rawValue }
    }

    enum EnablementCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case enabled
        case disabledPresent
        case requiredMissing
        case indeterminate

        var testDescription: String { rawValue }
    }

    enum ConstraintLocation: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case root
        case item

        var testDescription: String { rawValue }
    }

    enum ExpressionShapeCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case emptyExpression
        case incompleteTargetConstraint
        case mixedEnablementForms

        var testDescription: String { rawValue }
    }

    @Test("Questionnaire subjectType matches a declared, literal, absolute, or contained target")
    func validatesResolvedSubjectType() throws {
        let validSubjects: [JSONObject] = [
            ["type": "Patient", "identifier": ["system": "https://example.org/patient", "value": "one"]],
            [
                "type": "http://hl7.org/fhir/StructureDefinition/Patient",
                "identifier": ["system": "https://example.org/patient", "value": "two"]
            ],
            ["reference": "Patient/one"],
            ["reference": "https://example.org/fhir/Patient/one/_history/2"],
            ["reference": "#patient"]
        ]
        for subject in validSubjects {
            var objects = try basePairObjects()
            objects.questionnaire["subjectType"] = ["Patient"]
            objects.response["subject"] = subject
            if subject["reference"] as? String == "#patient" {
                objects.response["contained"] = [["resourceType": "Patient", "id": "patient"]]
            }
            let pair = try decodePair(objects)
            let issues = PairValidator().issues(
                questionnaire: pair.questionnaire,
                response: pair.response
            )
            #expect(!issues.contains { $0.code == .subjectType })
        }
    }

    @Test("Questionnaire subjectType rejects mismatches, conflicts, and unresolved targets")
    func rejectsInvalidSubjectType() throws {
        let invalidSubjects: [JSONObject] = [
            ["type": "Practitioner", "reference": "Practitioner/one"],
            ["type": "Patient", "reference": "Practitioner/one"],
            ["type": "https://not-hl7.example/Patient", "reference": "Patient/one"],
            ["reference": "urn:uuid:78f7199c-ea39-4d68-9311-bdc1d25ad709"],
            ["reference": "#missing"]
        ]
        for subject in invalidSubjects {
            var objects = try basePairObjects()
            objects.questionnaire["subjectType"] = ["Patient"]
            objects.response["subject"] = subject
            let pair = try decodePair(objects)
            let issues = PairValidator().issues(
                questionnaire: pair.questionnaire,
                response: pair.response
            )
            #expect(issues.contains {
                $0.code == .subjectType && $0.path == "QuestionnaireResponse.subject"
            })
        }
    }

    @Test("The unmutated base pair is issue-free, so every mutation below is the cause")
    func basePairIsIssueFree() throws {
        let pair = try decodePair(try basePairObjects())
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.isEmpty)
    }

    @Test("Text length uses the same characters as the form", arguments: ["👍🏽", "🇦🇹", "e\u{301}"])
    func textLengthMatchesForm(value: String) throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        definition["type"] = "string"
        definition["maxLength"] = 1
        appendExtension(["url": minLength, "valueInteger": 1], to: &definition)
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        var response = try question(in: objects.response)
        response["answer"] = [["valueString": value]]
        try replaceQuestion(in: &objects.response, with: response)
        let pair = try decodePair(objects)
        #expect(PairValidator().issues(questionnaire: pair.questionnaire, response: pair.response).isEmpty)
    }

    @Test("Response item text may be omitted or equal the base text", arguments: [nil, "Question"])
    func acceptsOmittedOrBaseResponseText(text: String?) throws {
        var objects = try basePairObjects()
        var response = try question(in: objects.response)
        response["text"] = text
        try replaceQuestion(in: &objects.response, with: response)
        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.isEmpty)
    }

    @Test("Response item text other than the base text is rejected, a translation included", arguments: ["¿Pregunta?", "Question?"])
    func rejectsResponseTextOtherThanTheBase(text: String) throws {
        var objects = try basePairObjects()
        var response = try question(in: objects.response)
        response["text"] = text
        try replaceQuestion(in: &objects.response, with: response)
        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.map(\.code) == [.itemText])
        #expect(issues.first?.path == "QuestionnaireResponse.item[0].item[0].text")
        #expect(issues.first?.severity == .error)
    }

    @Test("The response language is the base language or a translation language", arguments: ["en-US", "es", "ES"])
    func acceptsOfferedResponseLanguage(language: String) throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        definition["_text"] = ["extension": [translationJSON(language: "es", content: "¿Pregunta?")]]
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        objects.response["language"] = language
        var response = try question(in: objects.response)
        response["text"] = nil
        try replaceQuestion(in: &objects.response, with: response)
        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.isEmpty)
    }

    @Test("A response language the questionnaire does not offer is rejected", arguments: ["de", "en-GB"])
    func rejectsUnofferedResponseLanguage(language: String) throws {
        var objects = try basePairObjects()
        objects.response["language"] = language
        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.map(\.code) == [.responseLanguage])
        #expect(issues.first?.path == "QuestionnaireResponse.language")
        #expect(issues.first?.severity == .error)
    }

    @Test
    func rejectsMissingLanguages() throws {
        var objects = try basePairObjects()
        objects.questionnaire["language"] = nil
        objects.response["language"] = nil
        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.map(\.code) == [.questionnaireLanguageRequired, .responseLanguageRequired])
        #expect(issues.map(\.path) == ["Questionnaire.language", "QuestionnaireResponse.language"])
    }

    @Test("A text translates neither into the base language nor twice into one language", arguments: [
        ["EN-us"],
        ["es", "ES"]
    ])
    func rejectsConflictingTranslations(languages: [String]) throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        definition["_text"] = ["extension": languages.map { translationJSON(language: $0, content: "Traducción") }]
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.map(\.code) == [.questionnaireTranslation])
        #expect(issues.first?.path == "Questionnaire.item[0].item[0]._text.extension")
    }

    @Test("Rejects every deterministic answer-constraint family", arguments: AnswerRuleCase.allCases)
    func rejectsAnswerConstraintFamily(testCase: AnswerRuleCase) throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        var response = try question(in: objects.response)

        switch testCase {
        case .minimumLength:
            definition["type"] = "string"
            definition["extension"] = [extensionJSON(minLength, "valueInteger", 3)]
            response["answer"] = [["valueString": "no"]]
        case .maximumLength:
            definition["type"] = "string"
            definition["maxLength"] = 2
            response["answer"] = [["valueString": "long"]]
        case .decimalPlaces:
            definition["type"] = "decimal"
            definition["extension"] = [extensionJSON(maxDecimalPlaces, "valueInteger", 2)]
            response["answer"] = [["valueDecimal": 1.234]]
        case .minimumValue:
            definition["type"] = "decimal"
            definition["extension"] = [extensionJSON(minValue, "valueDecimal", 2)]
            response["answer"] = [["valueDecimal": 1]]
        case .maximumValue:
            definition["type"] = "decimal"
            definition["extension"] = [extensionJSON(maxValue, "valueDecimal", 2)]
            response["answer"] = [["valueDecimal": 3]]
        case .minimumQuantity:
            definition["type"] = "quantity"
            definition["extension"] = [
                extensionJSON(minQuantity, "valueQuantity", quantity(value: 3, code: "kg"))
            ]
            response["answer"] = [["valueQuantity": quantity(value: 2, code: "kg")]]
        case .maximumQuantity:
            definition["type"] = "quantity"
            definition["extension"] = [
                extensionJSON(maxQuantity, "valueQuantity", quantity(value: 3, code: "kg"))
            ]
            response["answer"] = [["valueQuantity": quantity(value: 4, code: "kg")]]
        case .unitOption:
            definition["type"] = "quantity"
            definition["extension"] = [
                extensionJSON(unitOption, "valueCoding", coding(system: Self.ucum, code: "kg"))
            ]
            response["answer"] = [["valueQuantity": quantity(value: 2, code: "g")]]
        case .unresolvedUnitValueSet:
            definition["type"] = "quantity"
            definition["extension"] = [
                extensionJSON(unitValueSet, "valueCanonical", "https://example.org/fhir/ValueSet/units|1.0.0")
            ]
            response["answer"] = [["valueQuantity": quantity(value: 2, code: "kg")]]
        case .attachmentMIMEType:
            definition["type"] = "attachment"
            definition["extension"] = [extensionJSON(mimeType, "valueCode", "image/png")]
            response["answer"] = [[
                "valueAttachment": ["contentType": "application/pdf", "size": 10]
            ]]
        case .attachmentSize:
            definition["type"] = "attachment"
            definition["extension"] = [extensionJSON(maxSize, "valueDecimal", 5)]
            response["answer"] = [[
                "valueAttachment": ["contentType": "image/png", "size": 10]
            ]]
        case .minimumOccurrence:
            definition["type"] = "choice"
            definition["repeats"] = true
            definition["extension"] = [extensionJSON(minOccurs, "valueInteger", 2)]
            response["answer"] = [["valueCoding": coding(code: "one")]]
        case .maximumOccurrence:
            definition["type"] = "choice"
            definition["repeats"] = true
            definition["extension"] = [extensionJSON(maxOccurs, "valueInteger", 1)]
            response["answer"] = [
                ["valueCoding": coding(code: "one")],
                ["valueCoding": coding(code: "two")]
            ]
        case .exclusiveOption:
            definition["type"] = "choice"
            definition["repeats"] = true
            definition["answerOption"] = [
                [
                    "valueCoding": coding(code: "none"),
                    "extension": [extensionJSON(optionExclusive, "valueBoolean", true)]
                ],
                ["valueCoding": coding(code: "other")]
            ]
            response["answer"] = [
                ["valueCoding": coding(code: "none")],
                ["valueCoding": coding(code: "other")]
            ]
        }

        try replaceQuestion(in: &objects.questionnaire, with: definition)
        try replaceQuestion(in: &objects.response, with: response)
        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.contains { $0.code == testCase.expectedCode })
    }

    @Test("Resolves an exact ValueSet or fails closed", arguments: ValueSetCase.allCases)
    func validatesAnswerValueSet(testCase: ValueSetCase) throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        var response = try question(in: objects.response)
        let canonical = "https://example.org/fhir/ValueSet/answers|1.0.0"
        definition["type"] = "choice"
        definition["answerValueSet"] = canonical
        response["answer"] = [[
            "valueCoding": coding(code: testCase == .nonmember ? "other" : "allowed")
        ]]
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        try replaceQuestion(in: &objects.response, with: response)

        let pair = try decodePair(objects)
        let valueSets = testCase == .unresolved ? [] : [try valueSet()]
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response,
            valueSets: valueSets
        )
        switch testCase {
        case .member:
            #expect(!issues.contains { [.answerValueSet, .valueSetUnresolved].contains($0.code) })
        case .nonmember:
            #expect(issues.contains { $0.code == .answerValueSet })
        case .unresolved:
            #expect(issues.contains { $0.code == .valueSetUnresolved })
        }
    }

    @Test
    func semanticCodingAndQuantityComparisonsIgnoreDisplaysButPreserveComputableIdentity() throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        var response = try question(in: objects.response)
        definition["type"] = "choice"
        definition["answerOption"] = [[
            "valueCoding": coding(code: "allowed", version: "source-version", display: "Publisher display")
        ]]
        response["answer"] = [[
            "valueCoding": coding(code: "allowed", version: "receiver-version", display: "Localized display")
        ]]
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        try replaceQuestion(in: &objects.response, with: response)
        var pair = try decodePair(objects)
        var issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(!issues.contains { $0.code == .answerOption })

        definition["type"] = "quantity"
        definition.removeValue(forKey: "answerOption")
        definition["extension"] = [
            extensionJSON(unitOption, "valueCoding", coding(system: Self.ucum, code: "kg")),
            extensionJSON(minQuantity, "valueQuantity", quantity(value: 1, code: "kg")),
            extensionJSON(maxQuantity, "valueQuantity", quantity(value: 3, code: "kg"))
        ]
        response["answer"] = [[
            "valueQuantity": quantity(value: 2, code: "kg", unit: "kilograms")
        ]]
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        try replaceQuestion(in: &objects.response, with: response)
        pair = try decodePair(objects)
        issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(!issues.contains { [.answerUnit, .answerQuantityBound].contains($0.code) })
    }

    @Test("Evaluates core enableWhen and status-aware required rules", arguments: EnablementCase.allCases)
    func evaluatesCoreEnablement(testCase: EnablementCase) throws {
        var objects = try basePairObjects()
        var questionnaireGroup = try group(in: objects.questionnaire)
        let trigger = try question(in: objects.questionnaire)
        var target = trigger
        target["linkId"] = "target"
        target["text"] = "Target question"
        target["required"] = true
        target["enableWhen"] = [[
            "question": "question",
            "operator": testCase == .indeterminate ? ">" : "=",
            "answerBoolean": testCase == .disabledPresent ? false : true
        ]]
        questionnaireGroup["item"] = [trigger, target]
        try replaceGroup(in: &objects.questionnaire, with: questionnaireGroup)

        var responseGroup = try group(in: objects.response)
        let triggerResponse = try question(in: objects.response)
        var targetResponse = triggerResponse
        targetResponse["linkId"] = "target"
        targetResponse["text"] = "Target question"
        targetResponse["answer"] = [["valueBoolean": true]]
        responseGroup["item"] = testCase == .requiredMissing
            ? [triggerResponse]
            : [triggerResponse, targetResponse]
        try replaceGroup(in: &objects.response, with: responseGroup)

        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        switch testCase {
        case .enabled:
            #expect(!issues.contains { [.itemDisabled, .requiredItem, .enableWhenEvaluation].contains($0.code) })
        case .disabledPresent:
            #expect(issues.contains { $0.code == .itemDisabled })
        case .requiredMissing:
            #expect(issues.contains { $0.code == .requiredItem })
        case .indeterminate:
            #expect(issues.contains { $0.code == .enableWhenEvaluation })
        }
    }

    @Test("Preserves unresolved warning target constraints", arguments: ConstraintLocation.allCases)
    func warningTargetConstraintIsReturnedWithoutRejectingPair(location: ConstraintLocation) throws {
        var objects = try basePairObjects()
        let constraint = targetConstraint(severity: "warning", key: "warn-\(location.rawValue)")
        switch location {
        case .root:
            appendExtension(constraint, to: &objects.questionnaire)
        case .item:
            var definition = try question(in: objects.questionnaire)
            appendExtension(constraint, to: &definition)
            try replaceQuestion(in: &objects.questionnaire, with: definition)
        }
        let resources = try decodePair(objects)
        let pair = try ResourcePair(
            questionnaire: resources.questionnaire,
            response: resources.response
        )
        #expect(pair.warnings.count == 1)
        #expect(pair.warnings.first?.severity == .warning)
        #expect(pair.warnings.first?.code == .expressionEngineRequired)
    }

    @Test("Coded enableWhen matches only when system and code are both equal", arguments: [false, true])
    func codedConditionSystemMatching(negated: Bool) throws {
        for expectedSystem in [nil, Self.codingSystem, "https://example.org/other-codes"] {
            var objects = try basePairObjects()
            var group = try group(in: objects.questionnaire)
            var trigger = try question(in: objects.questionnaire)
            var target = trigger
            let coding: JSONObject = ["system": Self.codingSystem, "code": "allowed"]
            trigger["type"] = "choice"
            trigger["answerOption"] = [["valueCoding": coding]]
            var expected: JSONObject = ["code": "allowed"]
            expected["system"] = expectedSystem
            target["linkId"] = "target"
            target["required"] = true
            target["enableWhen"] = [["question": "question", "operator": negated ? "!=" : "=", "answerCoding": expected]]
            group["item"] = [trigger, target]
            try replaceGroup(in: &objects.questionnaire, with: group)
            var responseGroup = try self.group(in: objects.response)
            var triggerResponse = try question(in: objects.response)
            var targetResponse = triggerResponse
            triggerResponse["answer"] = [["valueCoding": coding]]
            targetResponse["linkId"] = "target"
            let matches = expectedSystem == Self.codingSystem
            responseGroup["item"] = matches != negated ? [triggerResponse, targetResponse] : [triggerResponse]
            try replaceGroup(in: &objects.response, with: responseGroup)
            let pair = try decodePair(objects)
            let issues = PairValidator().issues(questionnaire: pair.questionnaire, response: pair.response)
            #expect(!issues.contains { $0.severity == .error })
            // A condition without a system is reported, since it matches only answers without a system.
            #expect(issues.filter { $0.code == .codingSystem }.map(\.path) == (expectedSystem == nil
                ? ["Questionnaire.item[0].item[1].enableWhen[0].answerCoding"]
                : []))
        }
    }

    @Test("Built-in pair expressions share the form's item scopes and variables", arguments: [true, false])
    func builtInPairExpressionScopes(validAnswer: Bool) throws {
        var objects = try basePairObjects()
        appendExtension([
            "url": "http://hl7.org/fhir/StructureDefinition/variable",
            "valueExpression": ["language": "text/fhirpath", "name": "globalValue", "expression": "1"]
        ], to: &objects.questionnaire)
        var definition = try question(in: objects.questionnaire)
        appendExtension([
            "url": "http://hl7.org/fhir/StructureDefinition/variable",
            "valueExpression": ["language": "text/fhirpath", "name": "itemValue", "expression": "%globalValue + 1"]
        ], to: &definition)
        appendExtension([
            "url": enableWhenExpression,
            "valueExpression": ["language": "text/fhirpath", "expression": "%itemValue = 2 and $this.linkId = 'question'"]
        ], to: &definition)
        appendExtension(targetConstraint(
            severity: "error",
            key: "answer-scope",
            expression: "$this = \(validAnswer) and %itemValue = 2 and %qitem.linkId = 'question' and %context.linkId = 'question'"
        ), to: &definition)
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        let resources = try decodePair(objects)
        let evaluator = try PairExpressionEvaluator.fhirPath(questionnaire: resources.questionnaire, response: resources.response)
        let issues = PairValidator(expressionEvaluator: evaluator).issues(questionnaire: resources.questionnaire, response: resources.response)
        #expect(!issues.contains { [.expressionEvaluation, .enableWhenEvaluation, .itemDisabled].contains($0.code) })
        #expect(issues.contains { $0.code == .targetConstraint } == !validAnswer)
    }

    @Test("An unanswered optional item has no answer constraint to evaluate")
    func unansweredOptionalItemConstraint() throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        definition["required"] = false
        appendExtension(targetConstraint(severity: "error", key: "optional", expression: "$this = true"), to: &definition)
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        objects.response["item"] = []
        let resources = try decodePair(objects)
        let evaluator = try PairExpressionEvaluator.fhirPath(questionnaire: resources.questionnaire, response: resources.response)
        let issues = PairValidator(expressionEvaluator: evaluator).issues(questionnaire: resources.questionnaire, response: resources.response)
        #expect(!issues.contains { [.expressionEvaluation, .targetConstraint].contains($0.code) })
    }

    @Test("Blocks unresolved error target constraints", arguments: ConstraintLocation.allCases)
    func errorTargetConstraintBlocksPair(location: ConstraintLocation) throws {
        var objects = try basePairObjects()
        let constraint = targetConstraint(severity: "error", key: "error-\(location.rawValue)")
        switch location {
        case .root:
            appendExtension(constraint, to: &objects.questionnaire)
        case .item:
            var definition = try question(in: objects.questionnaire)
            appendExtension(constraint, to: &definition)
            try replaceQuestion(in: &objects.questionnaire, with: definition)
        }
        let pair = try decodePair(objects)
        #expect(throws: ContractError.self) {
            try ResourcePair(
                questionnaire: pair.questionnaire,
                response: pair.response
            )
        }
    }

    @Test("Rejects malformed expression contracts", arguments: ExpressionShapeCase.allCases)
    func rejectsMalformedExpressionShape(testCase: ExpressionShapeCase) throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        switch testCase {
        case .emptyExpression:
            appendExtension([
                "url": enableWhenExpression,
                "valueExpression": ["language": "text/fhirpath", "expression": "  "]
            ], to: &definition)
        case .incompleteTargetConstraint:
            appendExtension([
                "url": targetConstraintURL,
                "extension": [
                    ["url": "severity", "valueCode": "error"],
                    ["url": "expression", "valueExpression": [
                        "language": "text/fhirpath",
                        "expression": "true"
                    ]]
                ]
            ], to: &definition)
        case .mixedEnablementForms:
            definition["enableWhen"] = [[
                "question": "question",
                "operator": "exists",
                "answerBoolean": true
            ]]
            appendExtension([
                "url": enableWhenExpression,
                "valueExpression": ["language": "text/fhirpath", "expression": "true"]
            ], to: &definition)
        }
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        let pair = try decodePair(objects)
        let issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.contains { $0.code == .expressionShape })
    }

    @Test
    func enableWhenExpressionFailsClosedOnlyForCompletedOrAmendedResponses() throws {
        var objects = try basePairObjects()
        var definition = try question(in: objects.questionnaire)
        appendExtension([
            "url": enableWhenExpression,
            "valueExpression": ["language": "text/fhirpath", "expression": "true"]
        ], to: &definition)
        try replaceQuestion(in: &objects.questionnaire, with: definition)
        var pair = try decodePair(objects)
        var issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(issues.contains { $0.code == .expressionEngineRequired && $0.severity == .error })

        objects.response["status"] = "in-progress"
        pair = try decodePair(objects)
        issues = PairValidator().issues(
            questionnaire: pair.questionnaire,
            response: pair.response
        )
        #expect(!issues.contains { $0.code == .expressionEngineRequired })
    }
}


extension GroveQuestionnaireFHIRPairRuleTests {
    private struct PairObjects {
        var questionnaire: JSONObject
        var response: JSONObject
    }

    private struct DecodedPair {
        let questionnaire: ModelsR4.Questionnaire
        let response: ModelsR4.QuestionnaireResponse
    }

    private static let canonical = URL(string: "https://example.org/fhir/Questionnaire/pair-rules")!
    private static let codingSystem = "https://example.org/fhir/CodeSystem/answers"
    private static let ucum = "http://unitsofmeasure.org"

    private var minLength: String { "http://hl7.org/fhir/StructureDefinition/minLength" }
    private var minValue: String { "http://hl7.org/fhir/StructureDefinition/minValue" }
    private var maxValue: String { "http://hl7.org/fhir/StructureDefinition/maxValue" }
    private var minQuantity: String {
        "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-minQuantity"
    }
    private var maxQuantity: String {
        "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-maxQuantity"
    }
    private var maxDecimalPlaces: String { "http://hl7.org/fhir/StructureDefinition/maxDecimalPlaces" }
    private var unitOption: String { "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption" }
    private var unitValueSet: String { "http://hl7.org/fhir/StructureDefinition/questionnaire-unitValueSet" }
    private var mimeType: String { "http://hl7.org/fhir/StructureDefinition/mimeType" }
    private var maxSize: String { "http://hl7.org/fhir/StructureDefinition/maxSize" }
    private var minOccurs: String { "http://hl7.org/fhir/StructureDefinition/questionnaire-minOccurs" }
    private var maxOccurs: String { "http://hl7.org/fhir/StructureDefinition/questionnaire-maxOccurs" }
    private var optionExclusive: String {
        "http://hl7.org/fhir/StructureDefinition/questionnaire-optionExclusive"
    }
    private var targetConstraintURL: String { "http://hl7.org/fhir/StructureDefinition/targetConstraint" }
    private var enableWhenExpression: String {
        "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
    }

    private func basePairObjects() throws -> PairObjects {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: Self.canonical,
            version: "1.0.0",
            language: "en-US",
            title: "Pair Rules"
        ) {
            Section("section") {
                BooleanQuestion("question", "Question")
            }
        }
        let responses = QuestionnaireResponses(questionnaire: questionnaire)
        responses.responses["question"] = .init(value: .bool(true))
        let pair = try ResourceBuilder().pair(
            from: responses,
            renderedIn: questionnaireResponseTestLocale,
            authored: questionnaireResponseTestAuthoredAt,
            authoredTimeZone: questionnaireResponseTestTimeZone
        )
        return try PairObjects(
            questionnaire: object(pair.questionnaire),
            response: object(pair.response)
        )
    }

    private func object(_ resource: some Encodable) throws -> JSONObject {
        let data = try JSONEncoder().encode(resource)
        return try #require(JSONSerialization.jsonObject(with: data) as? JSONObject)
    }

    private func decodePair(_ objects: PairObjects) throws -> DecodedPair {
        let questionnaireData = try JSONSerialization.data(withJSONObject: objects.questionnaire)
        let responseData = try JSONSerialization.data(withJSONObject: objects.response)
        return try DecodedPair(
            questionnaire: JSONDecoder().decode(ModelsR4.Questionnaire.self, from: questionnaireData),
            response: JSONDecoder().decode(ModelsR4.QuestionnaireResponse.self, from: responseData)
        )
    }

    private func valueSet() throws -> ModelsR4.ValueSet {
        let object: JSONObject = [
            "resourceType": "ValueSet",
            "url": "https://example.org/fhir/ValueSet/answers",
            "version": "1.0.0",
            "status": "active",
            "compose": [
                "include": [[
                    "system": Self.codingSystem,
                    "concept": [["code": "allowed"]]
                ]]
            ]
        ]
        return try JSONDecoder().decode(
            ModelsR4.ValueSet.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
    }

    private func group(in object: JSONObject) throws -> JSONObject {
        try #require((object["item"] as? [JSONObject])?.first)
    }

    private func question(in object: JSONObject) throws -> JSONObject {
        let group = try group(in: object)
        return try #require((group["item"] as? [JSONObject])?.first)
    }

    private func replaceQuestion(in object: inout JSONObject, with question: JSONObject) throws {
        var group = try group(in: object)
        group["item"] = [question]
        object["item"] = [group]
    }

    private func replaceGroup(in object: inout JSONObject, with group: JSONObject) throws {
        object["item"] = [group]
    }

    private func appendExtension(_ newExtension: JSONObject, to object: inout JSONObject) {
        var extensions = object["extension"] as? [JSONObject] ?? []
        extensions.append(newExtension)
        object["extension"] = extensions
    }

    private func translationJSON(language: String, content: String) -> JSONObject {
        [
            "url": "http://hl7.org/fhir/StructureDefinition/translation",
            "extension": [
                ["url": "lang", "valueCode": language],
                ["url": "content", "valueString": content]
            ]
        ]
    }

    private func extensionJSON(_ url: String, _ valueKey: String, _ value: Any) -> JSONObject {
        ["url": url, valueKey: value]
    }

    private func coding(
        system: String = Self.codingSystem,
        code: String,
        version: String? = nil,
        display: String? = nil
    ) -> JSONObject {
        var coding: JSONObject = ["system": system, "code": code]
        coding["version"] = version
        coding["display"] = display
        return coding
    }

    private func quantity(value: Double, code: String, unit: String? = nil) -> JSONObject {
        var quantity: JSONObject = ["value": value, "system": Self.ucum, "code": code]
        quantity["unit"] = unit
        return quantity
    }

    private func targetConstraint(severity: String, key: String, expression: String = "true") -> JSONObject {
        [
            "url": targetConstraintURL,
            "extension": [
                ["url": "key", "valueId": key],
                ["url": "severity", "valueCode": severity],
                ["url": "human", "valueString": "Review this answer."],
                [
                    "url": "expression",
                    "valueExpression": ["language": "text/fhirpath", "expression": expression]
                ]
            ]
        ]
    }
}

extension GroveQuestionnaireFHIRPairRuleTests {
    enum WrittenPairCase: CaseIterable {
        case original, revision, nestedDuplicate, missingValueSet, missingEngine
    }

    @Test(arguments: WrittenPairCase.allCases)
    func writtenScopedPairUsesExistingPairValidator(_ control: WrittenPairCase) throws {
        var objects = try basePairObjects()
        var expected: ValidationIssue.Code?
        switch control {
        case .original:
            break
        case .revision:
            objects.response["questionnaire"] = Self.canonical.absoluteString + "|2.0.0"
            expected = .questionnaireCanonical
        case .nestedDuplicate:
            var section = try group(in: objects.response)
            let child = try question(in: objects.response)
            section["item"] = [child, child]
            objects.response["item"] = [section]
            expected = .itemDuplicate
        case .missingValueSet:
            var definition = try question(in: objects.questionnaire)
            var response = try question(in: objects.response)
            definition["type"] = "choice"
            definition["answerValueSet"] = "https://example.org/fhir/ValueSet/answers|1.0.0"
            response["answer"] = [["valueCoding": coding(code: "allowed")]]
            try replaceQuestion(in: &objects.questionnaire, with: definition)
            try replaceQuestion(in: &objects.response, with: response)
            expected = .valueSetUnresolved
        case .missingEngine:
            var definition = try question(in: objects.questionnaire)
            appendExtension([
                "url": enableWhenExpression,
                "valueExpression": ["language": "text/fhirpath", "expression": "true"]
            ], to: &definition)
            try replaceQuestion(in: &objects.questionnaire, with: definition)
            expected = .expressionEngineRequired
        }
        let pair = try decodePair(objects)
        let validator = PairValidator()
        let typed = validator.issues(questionnaire: pair.questionnaire, response: pair.response)
        let instrument = try JSONSerialization.data(withJSONObject: objects.questionnaire)
        let answers = try JSONSerialization.data(withJSONObject: objects.response)
        if let expected {
            #expect(typed.contains { $0.code == expected })
        } else {
            #expect(typed.isEmpty)
        }
        let inspected = try QuestionnairePairInspection.inspect(questionnaire: instrument, response: answers, validator: validator)
        #expect(inspected.questionnaire.selected && inspected.response.selected)
        #expect(inspected.pair == .issues(typed))
        #expect(inspected.questionnaire.result.outcome != .valid && inspected.response.result.outcome != .valid)
    }

    @Test
    func writtenPairSeparatesUnavailableModelAndUnsupportedSelection() throws {
        var objects = try basePairObjects()
        let instrument = try JSONSerialization.data(withJSONObject: objects.questionnaire)
        objects.response["status"] = 1
        let malformed = try QuestionnairePairInspection.inspect(
            questionnaire: instrument, response: JSONSerialization.data(withJSONObject: objects.response)
        )
        #expect(malformed.response.selected)
        #expect(malformed.pair == .modelUnavailable)
        objects.response["meta"] = ["profile": ["https://example.org/unsupported"]]
        let unsupported = try QuestionnairePairInspection.inspect(
            questionnaire: instrument, response: JSONSerialization.data(withJSONObject: objects.response)
        )
        #expect(!unsupported.response.selected)
        #expect(unsupported.pair == .unsupportedResource)
    }
}
