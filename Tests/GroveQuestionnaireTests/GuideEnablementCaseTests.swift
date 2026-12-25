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
            #expect(occurrences.count == expected.count, "\(id)")
            for occurrence in occurrences {
                let linkId = try #require(enablement.items[occurrence.item].linkId)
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
            let target = try #require(try enablement.evaluate(answers: response).occurrences.last)
            #expect(target.isEnabled == entry["expected"] as? Bool, "\(id)")
        }
    }
}
