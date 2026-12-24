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


struct GuideEnableWhen99Tests {
    private typealias JSONObject = [String: Any]

    private struct Operands {
        let operation: String
        let condition: JSONObject
        let answers: [JSONObject]
    }

    struct DateBoundCase: Sendable, CustomTestStringConvertible {
        let type: String
        let bound: String
        let value: String
        let answer: String
        let isValid: Bool

        var testDescription: String { "\(answer) against \(bound) \(value)" }
    }

    /// The cases the guide decides differently from Grove's rules, which the form and the export share.
    ///
    /// Following the guide for these on one side only would make a completed response fail its export, so both sides
    /// have to change together. A case that comes to agree has to leave the list, or the test fails.
    private static let openCases: Set<String> = [
        // Fractions beyond 28 significant digits, which the guide's validator rounds away and Grove compares in full.
        "date-time-fraction-rounds-at-guide-decimal-precision",
        "time-rounding-keeps-an-exact-halfway-tie-even",
        "time-rounding-retains-digits-after-a-halfway-tie"
    ]

    static let dateBoundCases: [DateBoundCase] = [
        // A day without a time meets a bound with a time on that day.
        .init(type: "dateTime", bound: "minValue", value: "2026-09-01T00:00:00+01:00", answer: "2026-09-01", isValid: true),
        .init(type: "dateTime", bound: "minValue", value: "2026-09-01T00:00:00+01:00", answer: "2026-08-31", isValid: false),
        .init(type: "dateTime", bound: "maxValue", value: "2026-09-01T00:00:00+01:00", answer: "2026-09-01", isValid: true),
        // A partial bound keeps its precision: a day within it is neither before nor after it.
        .init(type: "date", bound: "minValue", value: "2026-08", answer: "2026-08-15", isValid: false),
        .init(type: "date", bound: "minValue", value: "2026-07", answer: "2026-08-15", isValid: true),
        .init(type: "date", bound: "maxValue", value: "2026", answer: "2026-05-01", isValid: false),
        .init(type: "date", bound: "maxValue", value: "2026-08", answer: "2026-07-31", isValid: true),
        // So does a partial answer.
        .init(type: "dateTime", bound: "minValue", value: "2026-08", answer: "2026-08", isValid: true),
        .init(type: "dateTime", bound: "minValue", value: "2026-08-15", answer: "2026-08", isValid: false),
        .init(type: "date", bound: "maxValue", value: "2026-08", answer: "2026", isValid: false),
        .init(type: "date", bound: "maxValue", value: "2026-08", answer: "2026-07", isValid: true),
        .init(type: "date", bound: "maxValue", value: "2026-08-31", answer: "2026-08-31", isValid: true),
        .init(type: "date", bound: "maxValue", value: "2026-08-31", answer: "2026-09-01", isValid: false),
        // Two values with a time compare as instants, whatever their offsets.
        .init(type: "dateTime", bound: "minValue", value: "2026-12-03T09:00:00+09:00", answer: "2026-12-03T01:00:00+01:00", isValid: true),
        .init(type: "dateTime", bound: "minValue", value: "2026-12-03T09:00:00+09:00", answer: "2026-12-03T00:59:59+01:00", isValid: false),
        .init(type: "dateTime", bound: "maxValue", value: "2026-12-03T09:00:00+09:00", answer: "2026-12-03T00:59:59+01:00", isValid: true)
    ]

    private static func fixture() throws -> JSONObject {
        let url = try #require(Bundle.module.url(forResource: "GuideEnableWhen99", withExtension: "json"))
        return try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSONObject)
    }

    private static func validationIssues(questionnaire: JSONObject, response: JSONObject) throws -> [ValidationIssue] {
        // The guide's pair-only fixtures omit profiles. Swift's public entry point checks them as well.
        let root = "https://grovealliance.org/fhir/questionnaire/StructureDefinition/"
        var questionnaire = questionnaire
        var response = response
        questionnaire["meta"] = ["profile": [root + "grove-questionnaire"]]
        response["meta"] = ["profile": [root + "grove-questionnaire-response"]]
        let decoder = JSONDecoder()
        let decodedQuestionnaire = try decoder.decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: questionnaire))
        let decodedResponse = try decoder.decode(ModelsR4.QuestionnaireResponse.self, from: JSONSerialization.data(withJSONObject: response))
        return PairValidator().issues(questionnaire: decodedQuestionnaire, response: decodedResponse).filter { $0.severity == .error }
    }

    private static func operands(_ entry: JSONObject) throws -> Operands {
        let operation = try #require(entry["operator"] as? String)
        let condition = try #require(entry["conditionAnswer"] as? JSONObject)
        let answers: [JSONObject] = if let repeated = entry["sourceAnswers"] as? [JSONObject] {
            repeated
        } else {
            [try #require(entry["sourceAnswer"] as? JSONObject)]
        }
        return Operands(operation: operation, condition: condition, answers: answers)
    }

    private static func compare(_ entry: JSONObject) throws -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        let operands = try operands(entry)
        let threshold = try #require(operands.condition.first)
        guard let expected = PairCondition(key: threshold.key, value: threshold.value) else {
            return nil
        }
        // The rules leave a condition quantity with a comparator, or with a unit code but no system, without an outcome.
        if case .quantity(let quantity) = expected, quantity.hasComparator || quantity.isPartlyCoded {
            return nil
        }
        let values = try operands.answers.compactMap { answer in
            let value = try #require(answer.first)
            return PairCondition(key: value.key, value: value.value)
        }
        guard values.count == operands.answers.count else {
            return nil
        }
        return PairCondition.test(operands.operation, expected: expected, answers: values)
    }

    @Test(arguments: ["comparisons", "supplementalComparisons"])
    func comparatorMatchesTheSignedGuide(section: String) throws {
        let cases = try #require(try Self.fixture()[section] as? [JSONObject])
        #expect(!cases.isEmpty)
        for entry in cases {
            let id = try #require(entry["id"] as? String)
            let expected = entry["expected"] as? Bool
            let agrees = try Self.compare(entry) == expected
            #expect(agrees != Self.openCases.contains(id), "\(id)")
        }
    }

    @Test
    func followsTheGuideNearestOccurrencePairs() throws {
        let cases = try #require(try Self.fixture()["pairs"] as? [JSONObject])
        #expect(!cases.isEmpty)
        let codes: [String: ValidationIssue.Code] = ["pair-item-disabled": .itemDisabled, "pair-required-item": .requiredItem]
        for entry in cases {
            let id = try #require(entry["id"] as? String)
            let questionnaire = try #require(entry["questionnaire"] as? JSONObject)
            let response = try #require(entry["response"] as? JSONObject)
            let expected = try #require(entry["issues"] as? [[String: String]]).map { issue in
                let rule = try #require(issue["rule"])
                let code = try #require(codes[rule])
                return "\(code.rawValue) \(try #require(issue["path"]))"
            }
            let actual = try Self.validationIssues(questionnaire: questionnaire, response: response)
            #expect(actual.map { "\($0.code.rawValue) \($0.path)" }.sorted() == expected.sorted(), "\(id)")
        }
    }

    @Test
    func fractionalLeapSecondIsInvalidAndIsStillAnAnswer() throws {
        let pairs = try #require(try Self.fixture()["pairs"] as? [JSONObject])
        let pair = try #require(pairs.first)
        var questionnaire = try #require(pair["questionnaire"] as? JSONObject)
        var response = try #require(pair["response"] as? JSONObject)
        questionnaire["item"] = [
            ["linkId": "source", "text": "Source", "type": "time"],
            [
                "linkId": "target", "text": "Target", "type": "string",
                "enableWhen": [["question": "source", "operator": "!=", "answerTime": "23:59:59"]]
            ]
        ]
        response["item"] = [
            ["linkId": "source", "answer": [["valueTime": "23:59:60.0"]]],
            ["linkId": "target", "answer": [["valueString": "Present"]]]
        ]
        let issues = try Self.validationIssues(questionnaire: questionnaire, response: response)
        #expect(issues.count == 2)
        #expect(Set(issues.map { "\($0.code.rawValue) \($0.path)" }) == [
            "answerType QuestionnaireResponse.item[0].answer[0]",
            "enableWhenEvaluation QuestionnaireResponse.item"
        ])
    }

    @Test(arguments: ["comparisons", "supplementalComparisons"])
    func validatesGuideComparisonsThroughPairs(section: String) throws {
        let fixture = try Self.fixture()
        let comparisons = try #require(fixture[section] as? [JSONObject]).filter { entry in
            if section == "comparisons" {
                return entry["operator"] as? String == "!="
            }
            let condition = entry["conditionAnswer"] as? JSONObject
            return condition?["answerQuantity"] != nil || condition?["answerCoding"] != nil
                || (entry["id"] as? String)?.hasPrefix("time-rounding-") == true
        }
        #expect(!comparisons.isEmpty)
        let pairs = try #require(fixture["pairs"] as? [JSONObject])
        let pair = try #require(pairs.first)
        let baseQuestionnaire = try #require(pair["questionnaire"] as? JSONObject)
        let baseResponse = try #require(pair["response"] as? JSONObject)
        let types = ["answerQuantity": "quantity", "answerTime": "time", "answerDateTime": "dateTime"]
        for entry in comparisons {
            let id = try #require(entry["id"] as? String)
            guard !Self.openCases.contains(id) else {
                continue
            }
            let operands = try Self.operands(entry)
            var condition = operands.condition
            condition["question"] = "source"
            condition["operator"] = operands.operation
            let expected = entry["expected"] as? Bool
            var source: JSONObject = ["linkId": "source", "text": "Source", "type": "date", "repeats": true]
            if let coding = condition["answerCoding"] as? JSONObject {
                source["type"] = "choice"
                if section == "comparisons" {
                    let system = try #require(coding["system"] as? String)
                    source["answerOption"] = ["a", "b"].map { ["valueCoding": ["system": system, "code": $0]] }
                } else {
                    source["answerOption"] = operands.answers
                }
            } else if let type = condition.keys.compactMap({ types[$0] }).first {
                source["type"] = type
            }
            var questionnaire = baseQuestionnaire
            questionnaire["item"] = [
                source,
                ["linkId": "target", "text": "Target", "type": "string", "enableWhen": [condition]]
            ]
            var response = baseResponse
            let target: JSONObject = ["linkId": "target", "answer": [["valueString": "Present"]]]
            response["item"] = operands.answers.isEmpty ? [target] : [["linkId": "source", "answer": operands.answers], target]
            let actual = try Self.validationIssues(questionnaire: questionnaire, response: response)
            let expectedCodes: [ValidationIssue.Code] = switch expected {
            case true?: []
            case false?: [.itemDisabled]
            case nil: [.enableWhenEvaluation]
            }
            #expect(actual.map(\.code) == expectedCodes, "\(id) \(actual)")
        }
    }

    /// The guide's invalid pair case `pair-answer-quantity-with-comparator-against-a-bound` (grove-fhir ea2152d): an answer
    /// with a comparator states a bound, so it satisfies no `minQuantity`, and neither does a bound with a comparator.
    @Test(arguments: [("<", nil), (nil, ">="), (nil, nil)] as [(String?, String?)])
    func quantityWithAComparatorSatisfiesNoBound(answerComparator: String?, boundComparator: String?) throws {
        let pairs = try #require(try Self.fixture()["pairs"] as? [JSONObject])
        let pair = try #require(pairs.first)
        var questionnaire = try #require(pair["questionnaire"] as? JSONObject)
        var response = try #require(pair["response"] as? JSONObject)
        var bound: JSONObject = ["value": 1, "system": "http://unitsofmeasure.org", "code": "kg"]
        bound["comparator"] = boundComparator
        var answer: JSONObject = ["value": 70, "system": "http://unitsofmeasure.org", "code": "kg"]
        answer["comparator"] = answerComparator
        let minimum: JSONObject = ["url": "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-minQuantity", "valueQuantity": bound]
        questionnaire["item"] = [["linkId": "weight", "text": "Weight", "type": "quantity", "extension": [minimum]]]
        response["item"] = [["linkId": "weight", "answer": [["valueQuantity": answer]]]]
        let issues = try Self.validationIssues(questionnaire: questionnaire, response: response)
        // Without a comparator, 70 kg satisfies the minimum of 1 kg.
        let isBounded = answerComparator != nil || boundComparator != nil
        #expect(issues.map(\.code).contains(.answerQuantityBound) == isBounded, "\(issues)")
    }

    /// A date bound holds only when the answer provably lies within it, in the form and in the pair rules alike.
    @Test(arguments: dateBoundCases)
    func dateBoundsCompareByStatedComponents(testCase: DateBoundCase) throws {
        let pairs = try #require(try Self.fixture()["pairs"] as? [JSONObject])
        let pair = try #require(pairs.first)
        var questionnaire = try #require(pair["questionnaire"] as? JSONObject)
        var response = try #require(pair["response"] as? JSONObject)
        let key = testCase.type == "date" ? "valueDate" : "valueDateTime"
        let bound: JSONObject = ["url": "http://hl7.org/fhir/StructureDefinition/\(testCase.bound)", key: testCase.value]
        questionnaire["item"] = [["linkId": "visit", "text": "Visit", "type": testCase.type, "extension": [bound]]]
        response["item"] = [["linkId": "visit", "answer": [[key: testCase.answer]]]]
        let issues = try Self.validationIssues(questionnaire: questionnaire, response: response)
        #expect(issues.map(\.code).contains(.answerValueBound) == !testCase.isValid, "\(issues)")

        let prefilled: JSONObject = [
            "linkId": "visit", "text": "Visit", "type": testCase.type, "extension": [bound], "initial": [[key: testCase.answer]]
        ]
        questionnaire["item"] = [prefilled]
        questionnaire["status"] = "active"
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: questionnaire))
        let form = try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
        let task = try #require(form.sections.flatMap(\.tasks).first)
        let responses = QuestionnaireResponses(questionnaire: form)
        // Without an answer, every bound would hold.
        #expect(responses.hasResponse(for: task))
        #expect(responses.validateResponse(for: task).isOk == testCase.isValid)
    }

    /// A quantity bound with a comparator states no value an answer could meet, so the import refuses it.
    @Test(arguments: ["sdc-questionnaire-minQuantity", "sdc-questionnaire-maxQuantity"])
    func quantityBoundWithAComparatorIsRefused(bound: String) throws {
        let pairs = try #require(try Self.fixture()["pairs"] as? [JSONObject])
        let pair = try #require(pairs.first)
        var questionnaire = try #require(pair["questionnaire"] as? JSONObject)
        let quantity: JSONObject = ["value": 1, "comparator": ">=", "system": "http://unitsofmeasure.org", "code": "kg"]
        let limit: JSONObject = ["url": "http://hl7.org/fhir/uv/sdc/StructureDefinition/\(bound)", "valueQuantity": quantity]
        questionnaire["item"] = [["linkId": "weight", "text": "Weight", "type": "quantity", "extension": [limit]]]
        questionnaire["status"] = "active"
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: questionnaire))
        #expect {
            try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock)
        } throws: { error in
            guard case .quantityBoundWithComparator(taskLinkId: "weight")? = error as? GroveQuestionnaire.Questionnaire.ConversionError else {
                return false
            }
            return true
        }
    }

    @Test(arguments: ["decimal", "quantity"])
    func preservesPreciseNumbersThroughPairValidation(type: String) throws {
        let pairs = try #require(try Self.fixture()["pairs"] as? [JSONObject])
        let pair = try #require(pairs.first)
        var questionnaire = try #require(pair["questionnaire"] as? JSONObject)
        var response = try #require(pair["response"] as? JSONObject)
        let precise = NSDecimalNumber(string: "1.0000000000000001")
        let quantity: JSONObject = ["system": "http://unitsofmeasure.org", "code": "kg"]
        let isQuantity = type == "quantity"
        let suffix = isQuantity ? "Quantity" : "Decimal"
        let answer: Any = isQuantity ? quantity.merging(["value": precise]) { _, rhs in rhs } : precise
        let threshold: Any = isQuantity ? quantity.merging(["value": 1]) { _, rhs in rhs } : 1
        response["item"] = [
            ["linkId": "source", "answer": [["value" + suffix: answer]]],
            ["linkId": "target", "answer": [["valueString": "Present"]]]
        ]
        let encoded = try JSONSerialization.data(withJSONObject: response)
        #expect(String(decoding: encoded, as: UTF8.self).contains("1.0000000000000001"))
        for (operation, expectedCodes) in [(">", []), ("=", [ValidationIssue.Code.itemDisabled])] {
            questionnaire["item"] = [
                ["linkId": "source", "text": "Source", "type": type],
                [
                    "linkId": "target", "text": "Target", "type": "string",
                    "enableWhen": [["question": "source", "operator": operation, "answer" + suffix: threshold]]
                ]
            ]
            let issues = try Self.validationIssues(questionnaire: questionnaire, response: response)
            #expect(issues.map(\.code) == expectedCodes, "\(type) \(operation) \(issues)")
        }
    }
}
