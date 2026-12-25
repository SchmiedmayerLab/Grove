//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire
import GroveQuestionnaireFHIR
import ModelsR4
import Testing


/// The answers a choice question takes, which its options decide.
struct ChoiceAnswerTests {
    private typealias JSONObject = [String: Any]

    /// Two options of one type, as JSON values.
    struct Options: Sendable {
        let key: String
        let first: String
        let second: String
    }

    private static func decode<Resource: Decodable>(_ type: Resource.Type, _ object: JSONObject) throws -> Resource {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
    }

    /// Each case states whether the HL7 FHIR Validator accepts the answer.
    @Test
    func answersFollowTheOptions() throws {
        let url = try #require(Bundle.module.url(forResource: "ChoiceAnswerCases", withExtension: "json"))
        let fixture = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? JSONObject)
        let valueSet = try Self.decode(ModelsR4.ValueSet.self, #require(fixture["choiceAnswerValueSet"] as? JSONObject))
        let cases = try #require(fixture["choiceAnswerCases"] as? [JSONObject])
        #expect(cases.count == 42)
        for entry in cases {
            let id = try #require(entry["id"] as? String)
            let questionnaire = try Self.decode(ModelsR4.Questionnaire.self, [
                "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/choice", "version": "1.0.0",
                "status": "active", "language": "en-US", "item": [try #require(entry["item"])]
            ])
            let response = try Self.decode(ModelsR4.QuestionnaireResponse.self, [
                "resourceType": "QuestionnaireResponse", "questionnaire": "https://example.org/Questionnaire/choice|1.0.0",
                "status": "completed", "item": [["linkId": "q", "answer": [try #require(entry["answer"])]]]
            ])
            let found = PairValidator().issues(questionnaire: questionnaire, response: response, valueSets: [valueSet])
                .filter { $0.path.hasPrefix("QuestionnaireResponse.item[0].answer[0]") }
            #expect(try found.isEmpty == #require(entry["valid"] as? Bool), "\(id): \(found)")
        }
    }

    /// The form offers every kind of option by its value, and the exported answer has the option's type and passes the pair rules.
    @Test(arguments: ["choice", "open-choice"], [
        Options(key: "valueString", first: #""Tea""#, second: #""Coffee""#),
        Options(key: "valueInteger", first: "1", second: "2"),
        Options(key: "valueDate", first: #""2026-01-02""#, second: #""2027-03""#),
        Options(key: "valueTime", first: #""08:00:00""#, second: #""09:30:00.25""#)
    ])
    func formAnswersWithEveryOption(type: String, option: Options) throws {
        let condition = option.key.replacingOccurrences(of: "value", with: "answer")
        let resource = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: Data("""
            {"resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/choice", "version": "1.0.0",
             "status": "active", "language": "en-US", "subjectType": ["Patient"],
             "meta": {"profile": ["https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire"]}, "item": [
                {"linkId": "q", "text": "Question", "type": "\(type)",
                 "answerOption": [{"\(option.key)": \(option.first)}, {"\(option.key)": \(option.second)}]},
                {"linkId": "second", "text": "Second", "type": "display",
                 "enableWhen": [{"question": "q", "operator": "=", "\(condition)": \(option.second)}]}
             ]}
            """.utf8))
        let questionnaire = try GroveQuestionnaire.Questionnaire(resource, clock: questionnaireResponseTestClock)
        let tasks = questionnaire.sections.flatMap(\.tasks)
        let question = try #require(tasks.first { $0.id == "q" })
        let gated = try #require(tasks.first { $0.id == "second" })
        guard case .choice(let config) = question.kind.variant else {
            Issue.record("Not a choice")
            return
        }
        let values = [option.first, option.second]
        #expect(config.options.map(\.title.base) == values.map { $0.replacingOccurrences(of: "\"", with: "") })
        for (index, choice) in config.options.enumerated() {
            let responses = QuestionnaireResponses(questionnaire: questionnaire)
            responses.responses["q"] = .init(value: .choice(.init(selectedOptions: [choice.id])))
            #expect(responses.shouldEnable(task: gated) == (index == 1))
            let pair = try ResourceBuilder().pair(
                from: responses,
                renderedIn: questionnaireResponseTestLocale,
                authored: questionnaireResponseTestAuthoredAt,
                authoredTimeZone: questionnaireResponseTestTimeZone
            )
            let response = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(pair.response)) as? JSONObject)
            let answer = try #require(((response["item"] as? [JSONObject])?.first?["answer"] as? [JSONObject])?.first)
            let expected = try JSONSerialization.jsonObject(with: Data("[\(values[index])]".utf8)) as? [NSObject]
            #expect(answer[option.key] as? NSObject == expected?.first)
            #expect(PairValidator().issues(questionnaire: resource, response: pair.response).isEmpty)
        }
    }
}
