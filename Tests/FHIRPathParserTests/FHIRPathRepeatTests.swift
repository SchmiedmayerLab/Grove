//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import FHIRPathParser
@testable import FHIRPathRuntime
import Foundation
import Testing


@Suite
struct FHIRPathRepeatTests {
    private static let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 1_700_000_000), timeZone: FHIRPathCalendar.utc)

    private func evaluate(_ expression: String, focus: [FHIRPathValue] = [], constants: [String: [FHIRPathValue]] = [:]) throws -> [FHIRPathValue] {
        try FHIRPathExpression.evaluate(expression: expression, context: .init(focus: focus, constants: constants, clock: Self.clock))
    }

    private func evaluate(_ expression: String, json: String) throws -> [FHIRPathValue] {
        let resource = FHIRPathValue.object(try FHIRPathNode(jsonData: Data(json.utf8)))
        return try evaluate(expression, focus: [resource], constants: ["resource": [resource]])
    }

    @Test(arguments: [true, false])
    func questionnaireNestedItemText(hasText: Bool) throws {
        let text = hasText ? #", "text": "Measurement""# : ""
        let questionnaire = """
        {"resourceType":"Questionnaire", "item":[
          {"linkId":"g1", "type":"group", "item":[
            {"linkId":"g2", "type":"group", "item":[
              {"linkId":"q", "type":"integer"\(text)}
            ]}
          ]}
        ], "extension":[{"url":"urn:unrelated", "item":[{"linkId":"outside", "type":"string"}]}]}
        """
        #expect(try evaluate("repeat(item).where(type != 'group').all(text.exists())", json: questionnaire) == [.boolean(hasText)])
        let links = try evaluate("repeat(item).linkId", json: questionnaire)
        #expect(Set(links) == [.string("g1"), .string("g2"), .string("q")])
        #expect(links.count == 3)
    }

    @Test(arguments: ["none", "root", "answer"])
    func questionnaireResponseSiblingDistinctness(duplicateAt: String) throws {
        let answered = #"{"linkId":"same", "answer":[{"valueInteger":1}]}"#
        let rootDuplicate = duplicateAt == "root" ? ", \(answered)" : ""
        let answerDuplicate = duplicateAt == "answer" ? ", \(answered)" : ""
        let response = """
        {"resourceType":"QuestionnaireResponse", "item":[
          \(answered)\(rootDuplicate),
          {"linkId":"parent", "answer":[{"valueBoolean":true, "item":[\(answered)\(answerDuplicate)]}]}
        ]}
        """
        let resourceRule = "(QuestionnaireResponse|repeat(answer|item)).select(item.where(answer.value.exists()).linkId.isDistinct()).allTrue()"
        let itemRule = "repeat(answer|item).select(item.where(answer.value.exists()).linkId.isDistinct()).allTrue()"
        #expect(try evaluate(resourceRule, json: response) == [.boolean(duplicateAt == "none")])
        #expect(try evaluate("item.where(linkId = 'parent').select(\(itemRule))", json: response) == [.boolean(duplicateAt != "answer")])
    }

    @Test
    func studyActionProjection() throws {
        let plan = """
        {"resourceType":"PlanDefinition", "url":"https://example.org/plan", "action":[
          {"id":"parent", "action":[
            {"id":"pinned", "definitionCanonical":"https://example.org/measure|1"},
            {"id":"nested", "action":[{"id":"unpinned", "definitionCanonical":"https://example.org/measure"}]},
            {"id":"uri", "definitionUri":"https://example.org/instructions"}
          ]}
        ]}
        """
        let actions = try evaluate("repeat(action).id", json: plan)
        #expect(Set(actions) == [.string("parent"), .string("pinned"), .string("nested"), .string("unpinned"), .string("uri")])
        #expect(actions.count == 5)
        let definitions = try evaluate("repeat(action).definition", json: plan)
        #expect(Set(definitions) == [
            .string("https://example.org/measure|1"),
            .string("https://example.org/measure"),
            .string("https://example.org/instructions")
        ])
        #expect(definitions.count == 3)
        // The JSON-backed evaluator cannot yet distinguish canonical from URI in a choice.
        #expect(throws: FHIRPathEvaluationError.self) {
            try evaluate("repeat(action).definition.ofType(canonical)", json: plan)
        }
    }

    @Test
    func emptyAndPerItemProjection() throws {
        #expect(try evaluate("{}.repeat(%undefined)").isEmpty)
        #expect(try evaluate("1.repeat({})").isEmpty)
        let results = try evaluate("(1 | 3).repeat(iif($this < %limit, $this + 1, {}))", constants: ["limit": [.integer(4)]])
        #expect(Set(results) == [.integer(2), .integer(3), .integer(4)])
        #expect(results.count == 3)
    }

    @Test
    func duplicatesAndCyclesUseFHIRPathEquality() throws {
        #expect(try evaluate("(1 | 1.0).repeat($this)") == [.integer(1)])
        let dates = try evaluate("(@2026-01 | @2026-01-15).repeat($this)")
        #expect(dates.count == 2, "indeterminate equality must not eliminate an item")
        let types = try evaluate("(1 | true | '1').repeat($this)")
        #expect(Set(types) == [.integer(1), .boolean(true), .string("1")])
        #expect(types.count == 3)
        let cycle = try evaluate("1.repeat(3 - $this)")
        #expect(Set(cycle) == [.integer(1), .integer(2)])
        #expect(cycle.count == 2)
        #expect(try evaluate("1.repeat(2.combine(2))") == [.integer(2)])
        #expect(try evaluate("repeat(item).count()", json: #"{"item":[{"linkId":"same"},{"linkId":"same"}]}"#) == [.integer(1)])
    }

    @Test
    func followsDeepFiniteProjection() throws {
        var root: FHIRPathNode = .object(["linkId": .string("leaf")])
        for index in 0..<64 {
            root = .object(["linkId": .string("group\(index)"), "item": .array([root])])
        }
        #expect(try evaluate("repeat(item).count()", focus: [.object(root)]) == [.integer(64)])
    }

    @Test(arguments: ["{}.repeat()", "{}.repeat(1, 2)", "1.repeat()", "1.repeat(1, 2)"])
    func invalidArity(expression: String) throws {
        do {
            _ = try evaluate(expression)
            Issue.record("Expected malformed repeat() arity")
        } catch FHIRPathEvaluationError.malformedExpression {
            // Arity is checked even on empty input.
        }
    }

    @Test(arguments: [
        "'x'.repeat(iif($this.length() < 524288, $this & $this, {}))",
        "'x'.repeat(iif($this.length() < 524288, $this + $this, {}))",
        "'xx'.repeat(iif($this.length() < 300000, $this.combine($this).join($this), {}))",
        "(1 | 2).repeat('a'.repeat(iif($this.length() < 131072, $this & $this, {})).count())"
    ])
    func generatedExpansionExhaustsWorkBudget(expression: String) throws {
        do {
            _ = try evaluate(expression)
            Issue.record("Expected repeat() work limit")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
            // Includes exponential string growth and nested repeats sharing one budget.
        }
    }

    @Test
    func generatedIntegerOverflowThrows() throws {
        do {
            _ = try evaluate("1.repeat($this * 2)")
            Issue.record("Expected checked integer overflow in repeat()")
        } catch FHIRPathEvaluationError.typeMismatch {
            // Swift integer overflow must not terminate the evaluator during projection.
        }
    }

    @Test(arguments: ["$this - 1", "-$this", "$this.abs()", "$this div -1", "$this mod -1"])
    func integerBoundaryThrowsDuringProjection(projection: String) throws {
        do {
            _ = try evaluate("repeat(\(projection))", focus: [.integer(Int.min)])
            Issue.record("Expected checked integer overflow in repeat()")
        } catch FHIRPathEvaluationError.typeMismatch {
            // The seed is already at the integer boundary.
        }
    }

    @Test
    func replacementPreflightDeclinesUnsafeAllocation() throws {
        let value = String(repeating: "x", count: 65536)
        // A missing guard fails this test without performing the four-billion-byte replacement.
        do {
            try FHIRPathRepeatBudget().chargeReplacement(value, pattern: "x", substitution: value)
            Issue.record("Expected repeat() replacement preflight to refuse expansion")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func boundedReplacementProjectionExhaustsBudget() throws {
        let seed = String(repeating: "x", count: 1024)
        // Even a missing work guard can allocate at most one megabyte before the predicate stops.
        do {
            _ = try evaluate("%seed.repeat(iif($this.length() <= 1024, $this.replace('x', $this), {}))", constants: ["seed": [.string(seed)]])
            Issue.record("Expected repeat() replacement work limit")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func finiteStringProjection() throws {
        #expect(try evaluate("'x'.repeat(iif($this.length() < 2, $this.replace('x', 'yy'), {}))") == [.string("yy")])
        #expect(try evaluate("'ß'.repeat($this.upper())") == [.string("SS")])
        #expect(try evaluate("'x'.repeat(iif($this.length() < 3, $this.combine($this).join($this), {}))") == [.string("xxx")])
    }

    @Test(arguments: [true, false])
    func budgetSharedAcrossSiblingTraversals(useSelect: Bool) throws {
        // Each individual repeat costs about 393,000 units; three exceed the shared limit.
        let traversal = "'a'.repeat(iif($this.length() < 65536, $this & $this, {})).count()"
        let expression = useSelect ? "(1 | 2 | 3).select(\(traversal))" : "\(traversal) + \(traversal) + \(traversal)"
        do {
            _ = try evaluate(expression)
            Issue.record("Expected one shared repeat() work limit")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
            // Includes evaluator copies made by select(), and sibling calls on one evaluator.
        }
    }

    @Test
    func repeatBudgetIsFreshForEachEvaluation() throws {
        let expression = try FHIRPathExpression.parse("'a'.repeat(iif($this.length() < 65536, $this & $this, {})).count()")
        for _ in 0..<3 {
            #expect(try expression.evaluate(context: .init(clock: Self.clock)) == [.integer(16)])
        }
    }

    @Test(arguments: ["@2026-01-01 + %weekCount", "@2026-01-01.repeat($this + %weekCount)"])
    func calendarWeekOverflowThrows(expression: String) throws {
        let weeks = FHIRPathValue.quantity(value: Decimal(Int.max / 4 + 1), unit: "week")
        do {
            _ = try evaluate(expression, constants: ["weekCount": [weeks]])
            Issue.record("Expected checked conversion of weeks to days")
        } catch FHIRPathEvaluationError.typeMismatch(let message) {
            #expect(message == "Calendar week offset exceeds integer range")
        }
    }

    @Test
    func replacementOfOuterRepeatResultsIsBounded() throws {
        // The two repeat results each join to 1022 bytes. With the guard missing,
        // the replacement is approximately one MiB, rather than a multi-GiB allocation.
        let joined = "'x'.repeat(iif($this.length() < 512, $this & $this, {})).join()"
        do {
            _ = try evaluate("\(joined).replace('x', \(joined))")
            Issue.record("Expected repeat work limit in the outer replacement")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func checkedIntegerConsumerAfterRepeat() throws {
        do {
            _ = try evaluate("0.repeat(%max).first() + 1", constants: ["max": [.integer(Int.max)]])
            Issue.record("Expected checked overflow after repeat")
        } catch FHIRPathEvaluationError.typeMismatch {
        }
    }

    @Test
    func laterSelectSiblingUsesActiveBudget() throws {
        let source = String(repeating: "x", count: 1024)
        let expression = "(1 | 2).select(iif($this = 1, 0.repeat(1).count(), %source.replace('x', %source).length()))"
        do {
            _ = try evaluate(expression, constants: ["source": [.string(source)]])
            Issue.record("Expected shared active repeat limit in the second select item")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test(arguments: ["substring(0)", "substring(0, 65536)"])
    func substringCopiesChargedBeforeDiscard(substring: String) throws {
        let source = String(repeating: "x", count: 65536)
        let items = (1...16).map(FHIRPathValue.integer)
        let expression = "1.repeat(%items.select(%source.\(substring).length()).count())"
        do {
            _ = try evaluate(expression, constants: ["source": [.string(source)], "items": items])
            Issue.record("Expected repeat work limit before substring materialization")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func retainedSelectStringsChargedBeforeAppend() throws {
        let source = String(repeating: "x", count: 65536)
        let items = (1...16).map(FHIRPathValue.integer)
        do {
            _ = try evaluate("0.repeat(1).select(%items.select(%source).count())", constants: ["source": [.string(source)], "items": items])
            Issue.record("Expected repeat work limit for retained select strings")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func retainedCombineStringsChargedBeforeAppend() throws {
        let half = Array(repeating: FHIRPathValue.string(String(repeating: "x", count: 65536)), count: 8)
        do {
            _ = try evaluate("0.repeat(1).select(%half.combine(%half).count())", constants: ["half": half])
            Issue.record("Expected repeat work limit for retained combine strings")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func ordinaryReplacementDoesNotActivateRepeatLimit() throws {
        let source = String(repeating: "x", count: 1024)
        #expect(try evaluate("%source.replace('x', %source).length()", constants: ["source": [.string(source)]]) == [.integer(1048576)])
    }
}


extension FHIRPathRepeatTests {
    @Test
    func finiteNumericExpansionExhaustsComparisonBudget() throws {
        let count = (1...1500).count
        #expect(count * (count - 1) / 2 > 1_000_000)
        do {
            _ = try evaluate("0.repeat(iif($this < 1500, $this + 1, {}))")
            Issue.record("Expected repeat work limit for the 1500 distinct generated values")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
        let finite = try evaluate("0.repeat(iif($this < 100, $this + 1, {}))")
        #expect(finite.count == 100)
        #expect(Set(finite) == Set((1...100).map(FHIRPathValue.integer)))
    }

    @Test(arguments: ["%left | %right", "%left.union(%right)"])
    func duplicateUnionComparisonsConsumeBudget(expression: String) throws {
        let left = (1...1024).map(FHIRPathValue.integer)
        let right = Array(repeating: FHIRPathValue.integer(1024), count: 1024)
        let constants = ["left": left, "right": right]
        do {
            _ = try evaluate("0.repeat(1).select(\(expression)).count()", constants: constants)
            Issue.record("Expected repeat work limit for duplicate union comparisons")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
        #expect(try evaluate(expression, constants: constants) == left)
        let small: [String: [FHIRPathValue]] = [
            "left": [.integer(1), .integer(1), .integer(2)],
            "right": [.integer(2), .integer(3), .integer(3)]
        ]
        #expect(try evaluate("0.repeat(1).select(\(expression))", constants: small) == [.integer(1), .integer(1), .integer(2), .integer(3)])
    }

    @Test(arguments: ["%values.distinct().count()", "%values.isDistinct()"])
    func adjacentDistinctScansConsumeBudget(expression: String) throws {
        let values = (1...1500).map(FHIRPathValue.integer)
        do {
            _ = try evaluate("0.repeat(1).select(\(expression))", constants: ["values": values])
            Issue.record("Expected repeat work limit for distinct comparisons")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test(arguments: ["%needles in %haystack", "%haystack contains %needles"])
    func membershipScansConsumeBudget(expression: String) throws {
        let values = (1...1024).map { FHIRPathValue.string("v\($0)") }
        let needles = Array(repeating: FHIRPathValue.string("v1024"), count: 1024)
        do {
            _ = try evaluate("0.repeat(1).select(\(expression))", constants: ["haystack": values, "needles": needles])
            Issue.record("Expected repeat work limit for membership comparisons")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func pairwiseEqualityConsumesRemainingBudget() throws {
        let source = String(repeating: "x", count: 499500)
        let values = Array(repeating: FHIRPathValue.boolean(true), count: 1024)
        let first = "0.repeat(1).select(%source.substring(0).length() + %source.substring(0).length()).count() = 1"
        do {
            _ = try evaluate("(\(first)) and (%values = %values)", constants: ["source": [.string(source)], "values": values])
            Issue.record("Expected repeat work limit for pairwise equality")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func booleanConversionChargesCaseMappingBeforeDiscard() throws {
        let source = String(repeating: "x", count: 65536)
        let items = (1...16).map(FHIRPathValue.integer)
        do {
            _ = try evaluate(
                "0.repeat(1).select(%items.select(%source.toBoolean()).count())",
                constants: ["source": [.string(source)], "items": items]
            )
            Issue.record("Expected repeat work limit before lowercasing an external string")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
        #expect(try evaluate("%source.toBoolean()", constants: ["source": [.string(source)]]).isEmpty)
        #expect(try evaluate("0.repeat(1).select('YeS'.toBoolean())") == [.boolean(true)])
    }
}
