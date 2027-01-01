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
import Testing


/// The work of an enablement evaluation is at most a constant times the steps it counts. Each worst case of the reviews
/// is evaluated at two sizes, with an engine that gives true for every expression. Twice the size is about twice the
/// steps and less than three times the processor time, and the processor time stays within the budget of the expression
/// performance tests, eight ProMotion frames, for each 10,000 steps: a step took up to 3 µs in a debug build on the
/// runner.
@Suite(.timeLimit(.minutes(2)))
struct EnablementWorkTests {
    private typealias JSONObject = [String: Any]

    /// A worst case: its definitions and response at a size.
    struct WorstCase: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let size: Int
        let build: @Sendable (Int) -> (definitions: [Any], response: [Any])
    }

    static let worstCases: [WorstCase] = [
        // In each repetition of a group, a question beneath 30 more groups, the most the JSON of the public API nests,
        // searches all groups above it for its source. The compilation of the rules recurses over the depth of the
        // definitions, which the public API bounds by that nesting.
        WorstCase(testDescription: "deep nesting", size: 500) { size in
            var definition = item("q", "string", adding: ["enableWhen": [exists("flag")]])
            var response: JSONObject = ["linkId": "q", "answer": [["valueString": "a"]]]
            for level in (0..<30).reversed() {
                definition = item("g\(level)", "group", adding: ["item": [definition]])
                response = ["linkId": "g\(level)", "item": [response]]
            }
            let round = item("round", "group", adding: ["repeats": true, "item": [definition]])
            let rounds = Array(repeating: ["linkId": "round", "item": [response]] as JSONObject, count: size)
            return ([item("flag", "boolean"), round], [["linkId": "flag", "answer": [["valueBoolean": true]]]] + rounds)
        },
        // Each question depends on the one before it.
        WorstCase(testDescription: "wide siblings", size: 5_000) { size in
            let definitions = (0..<size).map { index in
                item("s\(index)", "string", adding: index == 0 ? [:] : ["enableWhen": [exists("s\(index - 1)")]])
            }
            let response = (0..<size).map { index -> JSONObject in ["linkId": "s\(index)", "answer": [["valueString": "a"]]] }
            return (definitions, response)
        },
        // A child beneath each of many answers compares all of them with a value none has.
        WorstCase(testDescription: "long answer lists", size: 20_000) { size in
            let child = item("child", "string", adding: ["enableWhen": [["question": "pick", "operator": "!=", "answerInteger": -1]]])
            let pick = item("pick", "integer", adding: ["repeats": true, "item": [child]])
            return ([pick], [["linkId": "pick", "answer": (0..<size).map { ["valueInteger": $0] }]])
        },
        // A child beneath each of a thousand answers has many conditions on the same question.
        WorstCase(testDescription: "many conditions on one source", size: 50) { size in
            let child = item("child", "string", adding: ["enableWhen": Array(repeating: exists("pick"), count: size), "enableBehavior": "all"])
            let pick = item("pick", "integer", adding: ["repeats": true, "item": [child]])
            return ([pick], [["linkId": "pick", "answer": (0..<1_000).map { ["valueInteger": $0] }]])
        },
        // Long texts that differ only in their last character, compared by many conditions.
        WorstCase(testDescription: "long texts", size: 2_000) { size in
            let prefix = String(repeating: "a", count: size)
            let equal: JSONObject = ["question": "text", "operator": "=", "answerString": prefix + "y"]
            let other = item("other", "string", adding: ["enableWhen": Array(repeating: equal, count: 50), "enableBehavior": "any"])
            return (
                [item("text", "string", adding: ["repeats": true]), other],
                [["linkId": "text", "answer": Array(repeating: ["valueString": prefix + "x"], count: 200)]]
            )
        },
        // Each expression beneath a repeated group writes a path through an omitted group with a long linkId.
        WorstCase(testDescription: "long linkIds", size: 20_000) { size in
            let expression: JSONObject = [
                "url": "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression",
                "valueExpression": ["language": "text/fhirpath", "expression": "true"]
            ]
            let nested = item("." + String(repeating: "n", count: size), "group", adding: ["item": [item("child", "string", adding: ["extension": [expression]])]])
            let round = item("round", "group", adding: ["repeats": true, "item": [nested]])
            return ([round], Array(repeating: ["linkId": "round"] as JSONObject, count: 100))
        },
        // Many definitions of one linkId each read the same answer with many members.
        WorstCase(testDescription: "answers with many members", size: 2_000) { size in
            var answer: JSONObject = ["valueInteger": 1]
            for index in 0..<size {
                answer["x\(index)"] = index
            }
            return (Array(repeating: item("q", "integer"), count: 100), [["linkId": "q", "answer": [answer]]])
        },
        // A time with a long fraction compared by many conditions with a short one.
        WorstCase(testDescription: "long fractions", size: 2_000) { size in
            let equal: JSONObject = ["question": "time", "operator": "=", "answerTime": "12:00:00.1"]
            let other = item("other", "string", adding: ["enableWhen": Array(repeating: equal, count: size), "enableBehavior": "any"])
            let time = "12:00:00." + String(repeating: "1", count: 10 * size)
            return ([item("time", "time"), other], [["linkId": "time", "answer": [["valueTime": time]]]])
        },
        // Many definitions of one group each look up the same item with a long linkId.
        WorstCase(testDescription: "long linkIds in duplicated groups", size: 20_000) { size in
            let linkID = String(repeating: "l", count: size)
            let group = item("g", "group", adding: ["item": [item(linkID, "string")]])
            return (Array(repeating: group, count: 100), [["linkId": "g", "item": [["linkId": linkID]]]])
        },
        // Many definitions of one linkId each read an answer whose one value has a long name none of them takes.
        WorstCase(testDescription: "long value names", size: 20_000) { size in
            let answer: JSONObject = ["value" + String(repeating: "x", count: size): 1]
            return (Array(repeating: item("q", "integer"), count: 100), [["linkId": "q", "answer": [answer]]])
        }
    ]

    private static func item(_ linkID: String, _ type: String, adding members: JSONObject = [:]) -> JSONObject {
        ["linkId": linkID, "type": type, "text": linkID].merging(members) { $1 }
    }

    private static func exists(_ question: String) -> JSONObject {
        ["question": question, "operator": "exists", "answerBoolean": true]
    }

    /// An answer is translated once, also where many definitions of its linkId read it, so its long time costs its
    /// steps once.
    @Test
    func anAnswerIsTranslatedOnce() {
        func steps(digits: Int) -> Int {
            let answer: JSONObject = ["valueTime": "12:00:00." + String(repeating: "1", count: digits)]
            let rules = PairEnableWhenRules(definitions: Array(repeating: Self.item("q", "time"), count: 100))
            let evaluated = PairOccurrences(
                rules: rules.compiled,
                layout: PairLayout(rules),
                response: [["linkId": "q", "answer": [answer]]],
                expression: nil
            )
            #expect(!evaluated.isTruncated)
            return evaluated.spentSteps
        }
        #expect(steps(digits: 64_000) - steps(digits: 1) == 1_000)
    }

    @Test(arguments: worstCases)
    func worstCasesStayWithinTheBound(_ worstCase: WorstCase) throws {
        func evaluate(size: Int) throws -> (steps: Int, time: Swift.Duration) {
            let (definitions, response) = worstCase.build(size)
            let rules = PairEnableWhenRules(definitions: definitions)
            let layout = PairLayout(rules)
            var occurrences: PairOccurrences?
            var wrotePaths = false
            let time = try ExpressionPerformanceTests.processorTime {
                let evaluated = PairOccurrences(
                    rules: rules.compiled,
                    layout: layout,
                    response: response,
                    reportsConditions: true
                ) { _, path in
                    path().map { _ in .value(true) } ?? .unavailable
                }
                wrotePaths = (try? evaluated.writtenPaths()) != nil
                occurrences = evaluated
            }
            let evaluated = try #require(occurrences)
            #expect(!evaluated.isTruncated)
            #expect(wrotePaths)
            return (evaluated.spentSteps, time)
        }
        let small = try evaluate(size: worstCase.size)
        let large = try evaluate(size: 2 * worstCase.size)
        // Twice the size is about twice the steps.
        #expect(Double(large.steps) / Double(small.steps) > 1.8)
        #expect(Double(large.steps) / Double(small.steps) < 2.2)
        #expect(large.time < small.time * 3, "\(small.steps) steps took \(small.time), \(large.steps) steps \(large.time)")
        let budget = ExpressionPerformanceTests.frame * 8 * large.steps / 10_000
        #expect(large.time < budget, "\(large.steps) steps took \(large.time)")
    }
}
