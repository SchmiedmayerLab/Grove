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


/// Questionnaires whose nested items combine `all` and `any`, which one `enableWhen` cannot state.
struct ConditionExportTests {
    struct Example: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// The items after the questions `a`, `b`, `c` and `d`, as JSON.
        let items: String
    }

    private static let either = #""enableBehavior":"any","enableWhen":[\#(isTrue("a")),\#(isTrue("b"))]"#
    private static let otherEither = #""enableBehavior":"any","enableWhen":[\#(isTrue("c")),\#(isTrue("d"))]"#
    private static let both = #""enableBehavior":"all","enableWhen":[\#(isTrue("c")),\#(isTrue("d"))]"#
    private static let examples = [
        Example(testDescription: "A question with a condition in a group with two", items: #"""
            {"linkId":"group","type":"group",\#(either),"item":[
              {"linkId":"first","type":"boolean","enableWhen":[\#(isTrue("c"))]},{"linkId":"second","type":"boolean"}]}
            """#),
        Example(testDescription: "A question and its group with two conditions each", items: #"""
            {"linkId":"group","type":"group",\#(either),"item":[{"linkId":"first","type":"boolean",\#(otherEither)}]}
            """#),
        Example(testDescription: "Two conditions in a group with other two", items: #"""
            {"linkId":"group","type":"group",\#(both),"item":[
              {"linkId":"first","type":"boolean",\#(either)},{"linkId":"second","type":"boolean"}]}
            """#),
        Example(testDescription: "A question with two conditions beneath a question", items: #"""
            {"linkId":"parent","type":"boolean","item":[{"linkId":"child","type":"boolean",\#(either)}]}
            """#),
        Example(testDescription: "A display with two conditions in a group beneath a question", items: #"""
            {"linkId":"parent","type":"boolean","item":[
              {"linkId":"group","type":"group","item":[{"linkId":"note","type":"display","text":"Note",\#(either)}]}]}
            """#),
        Example(testDescription: "A question with a condition beneath one with two in a group with other two", items: #"""
            {"linkId":"group","type":"group",\#(either),"item":[
              {"linkId":"parent","type":"boolean",\#(otherEither),"item":[
                {"linkId":"child","type":"boolean","enableWhen":[\#(isTrue("a"))]},
                {"linkId":"help","type":"display","text":"Help","enableWhen":[{"question":"parent","operator":"exists","answerBoolean":true}]}]}]}
            """#)
    ]

    private static func isTrue(_ question: String) -> String {
        #"{"question":"\#(question)","operator":"=","answerBoolean":true}"#
    }

    private static func questionnaire(_ items: String) throws -> ModelsR4.Questionnaire {
        let questions = ["a", "b", "c", "d"].map { #"{"linkId":"\#($0)","type":"boolean"}"# }.joined(separator: ",")
        return try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: Data(#"""
            {"resourceType":"Questionnaire","url":"https://example.org/Questionnaire/conditions","version":"1.0.0",
             "status":"active","language":"en-US","item":[\#(questions),\#(items)]}
            """#.utf8))
    }

    /// Whether each item is enabled, by its linkId, once the questions `answered` are answered with yes.
    private static func enabled(in questionnaire: ModelsR4.Questionnaire, answered: Set<String>) throws -> [String: Bool] {
        let enablement = try QuestionnaireEnablement(questionnaire: JSONEncoder().encode(questionnaire))
        func answers(_ items: [QuestionnaireItem]) -> [[String: Any]] {
            items.compactMap { item in
                guard let linkId = item.linkId.value?.string else {
                    return nil
                }
                let nested = answers(item.item ?? [])
                if item.type.value == .group {
                    return nested.isEmpty ? nil : ["linkId": linkId, "item": nested]
                }
                guard answered.contains(linkId) else {
                    return nil
                }
                let answer: [String: Any] = nested.isEmpty ? ["valueBoolean": true] : ["valueBoolean": true, "item": nested]
                return ["linkId": linkId, "answer": [answer]]
            }
        }
        let evaluation = try enablement.evaluate(answers: JSONSerialization.data(withJSONObject: answers(questionnaire.item ?? [])))
        return try Dictionary(uniqueKeysWithValues: evaluation.occurrences.map { occurrence in
            (try #require(enablement[occurrence.itemID].linkID), try #require(occurrence.isEnabled as Bool?)) // swiftlint:disable:this discouraged_optional_boolean
        })
    }

    /// An item states an expression or `enableWhen`, so the export refuses an item with both; `%qitem` is the item that
    /// states the expression, so the export does not move it to the group either.
    @Test
    func anExpressionIsNotMovedToAnotherItem() throws {
        let isFirst = GroveQuestionnaire.Questionnaire.Condition.expression("%qitem.linkId = 'first'")
        let tasks = ["first", "second"].map { id in
            GroveQuestionnaire.Questionnaire.Task(
                id: id, title: "Question", kind: .boolean, enabledCondition: isFirst && .hasResponse(taskId: "a")
            )
        }
        let questionnaire = GroveQuestionnaire.Questionnaire(
            metadata: .init(
                id: "expression",
                url: URL(string: "https://example.org/Questionnaire/expression"),
                version: "1.0.0",
                language: "en-US",
                title: "",
                explainer: ""
            ),
            sections: [
                .init(id: "questions", tasks: [.init(id: "a", title: "Question", kind: .boolean)]),
                .init(id: "group", tasks: tasks, fhirGroupId: "group")
            ]
        )
        #expect(throws: ExportError.self) { try ModelsR4.Questionnaire(questionnaire) }
    }

    /// The export enables the same items as the imported questionnaire, for every combination of answers.
    @Test(arguments: examples)
    func exportKeepsTheEnablement(example: Example) throws {
        let source = try Self.questionnaire(example.items)
        let exported = try ModelsR4.Questionnaire(GroveQuestionnaire.Questionnaire(source, clock: questionnaireResponseTestClock))
        let questions = ["a", "b", "c", "d", "parent"]
        for combination in 0..<(1 << questions.count) {
            let answered = Set(questions.enumerated().filter { combination & (1 << $0.offset) != 0 }.map(\.element))
            #expect(try Self.enabled(in: exported, answered: answered) == Self.enabled(in: source, answered: answered), "\(answered.sorted())")
        }
        // The form reads the same questionnaire from its export.
        let imported = try GroveQuestionnaire.Questionnaire(exported, clock: questionnaireResponseTestClock)
        let original = try GroveQuestionnaire.Questionnaire(source, clock: questionnaireResponseTestClock)
        #expect(imported.sections.flatMap(\.tasks).map(\.enabledCondition) == original.sections.flatMap(\.tasks).map(\.enabledCondition))
        #expect(imported.sections.map(\.enabledCondition) == original.sections.map(\.enabledCondition))
        #expect(
            imported.sections.flatMap(\.tasks).map { $0.groupPath.map(\.condition) }
                == original.sections.flatMap(\.tasks).map { $0.groupPath.map(\.condition) }
        )
    }

    /// A coding condition writes its system as stated: one that is a URI as written is exported with the same characters,
    /// and one that is not, which the export would otherwise write as another system, is refused, naming the item whose
    /// condition it is.
    @Test(arguments: ["urn:colors", "https://example.org/colors", "http://[", "urn:colors with space"])
    func aCodingConditionWritesItsSystemAsStated(system: String) throws {
        let questionnaire = GroveQuestionnaire.Questionnaire(
            url: try #require(URL(string: "https://example.org/fhir/Questionnaire/coding-system")),
            version: "1.0.0",
            language: "en-US",
            title: "Coding system"
        ) {
            GroveQuestionnaire.Questionnaire.Section(id: "entry", tasks: [
                .init(id: "color", title: "Color", kind: .choice(.init(
                    options: [.init(id: "red", title: "Red", fhirCoding: .init(system: URL(string: "urn:colors"), code: "red"))],
                    allowsMultipleSelection: false
                ))),
                .init(id: "shade", title: "Shade", kind: .boolean, isOptional: true, enabledCondition: .responseValueComparison(
                    taskId: "color", operator: .equal, value: .coding(system: system, code: "red")
                ))
            ])
        }
        guard !system.contains("[") && !system.contains(" ") else {
            let error = #expect(throws: ExportError.self) { try ModelsR4.Questionnaire(questionnaire) }
            #expect(error?.errorDescription == "The condition of 'shade' cannot be written: A condition on the answer of 'color' names the coding "
                + "system '\(system)', which is not a URI as written")
            return
        }
        let exported = try ModelsR4.Questionnaire(questionnaire)
        let condition = try #require(exported.item?.last?.enableWhen?.first)
        guard case .coding(let coding) = condition.answer else {
            Issue.record("The condition is written as a coding")
            return
        }
        #expect(coding.system?.value?.url.absoluteString.utf8.elementsEqual(system.utf8) == true)
        #expect(coding.code?.value?.string == "red")
    }
}
