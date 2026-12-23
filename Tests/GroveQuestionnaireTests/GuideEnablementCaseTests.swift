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


/// The guide's enablement cases, which state the items a set of answers enables where a response cannot show it.
@Suite(.timeLimit(.minutes(1)))
struct GuideEnablementCaseTests {
    private typealias JSONObject = [String: Any]

    private static func cases() throws -> [JSONObject] {
        let url = try #require(Bundle.module.url(forResource: "GuideEnablementCases", withExtension: "json"))
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSONObject)
        return try #require(fixture["enablementCases"] as? [JSONObject])
    }

    @Test
    func enablementFollowsTheGuide() throws {
        let cases = try Self.cases()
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
}
