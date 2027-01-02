//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaireFHIR
import Testing


/// The guide's shared cases for enablement: the items a set of answers enables, and the outcome of one comparison.
@Suite(.timeLimit(.minutes(1)))
struct GuideEnablementCaseTests {
    private typealias JSONObject = [String: Any]

    /// The cases whose condition or source answer cannot be read, with what the evaluation reports; every other case reads
    /// both and compares them.
    private static let routes: [String: (condition: [QuestionnaireEnablement.Condition.Problem], answers: [QuestionnaireEnablement.AnswerProblem.Kind])] = [
        "date-and-date-time-are-not-interchangeable": ([.answerTypeMismatch], []),
        "strings-do-not-use-lexical-order": ([.answerUnordered], []),
        "fractional-leap-second-is-not-admitted": ([.answerUnreadable], [.valueInvalid]),
        "invalid-calendar-date-is-indeterminate": ([.answerUnreadable], [.valueInvalid]),
        "leap-second-with-zero-fraction-is-invalid": ([.answerUnreadable], [.valueInvalid]),
        "malformed-temporal-answer-keeps-inequality-indeterminate": ([], [.valueInvalid]),
        "quantity-comparator-condition-is-indeterminate": ([.answerWithComparator], []),
        "quantity-comparator-condition-order-is-indeterminate": ([.answerWithComparator], []),
        "quantity-condition-without-system-is-indeterminate": ([.answerUnitWithoutSystem], []),
        "quantity-condition-without-system-order-is-indeterminate": ([.answerUnitWithoutSystem], [])
    ]

    private static func cases(_ section: String) throws -> [JSONObject] {
        let url = try #require(Bundle.module.url(forResource: "GuideEnablementCases", withExtension: "json"))
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSONObject)
        return try #require(fixture[section] as? [JSONObject])
    }

    @Test
    func enablementFollowsTheGuide() throws {
        let cases = try Self.cases("enablementCases")
        #expect(cases.count == 11)
        for entry in cases {
            let id = try #require(entry["id"] as? String)
            let resource: JSONObject = ["resourceType": "Questionnaire", "item": try #require(entry["items"])]
            let enablement = try QuestionnaireEnablement(questionnaire: JSONSerialization.data(withJSONObject: resource))
            let answers = try JSONSerialization.data(withJSONObject: try #require(entry["responseItems"]))
            let occurrences = try enablement.evaluate(answers: answers).occurrences
            let expected = try #require(entry["enabled"] as? JSONObject)
            let linkIds = try occurrences.map { try #require(enablement[$0.itemID].linkID) }
            #expect(linkIds.sorted() == expected.keys.sorted(), "\(id)")
            for occurrence in occurrences {
                let linkId = try #require(enablement[occurrence.itemID].linkID)
                #expect(occurrence.isEnabled == expected[linkId] as? Bool, "\(id) \(linkId)")
            }
        }
    }

    @Test
    func comparisonsFollowTheGuide() throws {
        let cases = try Self.cases("enableWhenComparisonCases")
        #expect(cases.count == 74)
        for entry in cases {
            let id = try #require(entry["id"] as? String)
            let answers = try entry["sourceAnswers"] as? [JSONObject] ?? [#require(entry["sourceAnswer"] as? JSONObject)]
            var condition = try #require(entry["conditionAnswer"] as? JSONObject)
            // The question has the type of its answers, or of the condition's answer without one.
            let type = try #require((answers.first ?? condition).keys.first)
                .replacing(/^(value|answer)/, with: "")
            condition["question"] = "source"
            condition["operator"] = entry["operator"]
            let source: JSONObject = [
                "linkId": "source", "type": type == "Coding" ? "choice" : type.prefix(1).lowercased() + type.dropFirst(), "repeats": true
            ]
            let resource: JSONObject = [
                "resourceType": "Questionnaire", "item": [source, ["linkId": "target", "type": "string", "enableWhen": [condition]]]
            ]
            let enablement = try QuestionnaireEnablement(questionnaire: JSONSerialization.data(withJSONObject: resource))
            let response = try JSONSerialization.data(withJSONObject: [["linkId": "source", "answer": answers] as JSONObject])
            let evaluation = try enablement.evaluate(answers: response)
            #expect(evaluation.occurrences.count == 2, "\(id)")
            let sourceOccurrence = try #require(evaluation.occurrences.first { enablement[$0.itemID].linkID == "source" }, "\(id)")
            let target = try #require(evaluation.occurrences.first { enablement[$0.itemID].linkID == "target" }, "\(id)")
            let expected = Self.routes[id] ?? (condition: [], answers: [])
            let problems = try #require(enablement[target.itemID].conditions.first).problems
            #expect(problems == expected.condition, "\(id)")
            #expect(evaluation.answerProblems.map(\.kind) == expected.answers, "\(id)")
            let result = try #require(target.conditions.first, "\(id)")
            #expect(result.outcome.holds == entry["expected"] as? Bool, "\(id)")
            #expect(target.isEnabled == entry["expected"] as? Bool, "\(id)")
            // Every answer counts, also one no condition can compare, and the condition reads them all.
            let paths = answers.indices.map { "QuestionnaireResponse.item[0].answer[\($0)]" }
            #expect(sourceOccurrence.state == .enabled, "\(id)")
            #expect(sourceOccurrence.answers == paths, "\(id)")
            if problems.isEmpty {
                #expect(result.sourceID == sourceOccurrence.id, "\(id)")
                #expect(result.answers == paths, "\(id)")
            }
        }
    }
}
