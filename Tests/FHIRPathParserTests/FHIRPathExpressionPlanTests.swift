//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import FHIRPathParser
@testable import FHIRPathRuntime
import Foundation
import Testing


@Suite
struct FHIRPathExpressionPlanTests {
    private static let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 1_700_000_000), timeZone: FHIRPathCalendar.utc)

    private static func object(_ json: String) throws -> FHIRPathValue {
        .object(try FHIRPathNode(jsonData: Data(json.utf8)))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func roundTrip(_ source: String, allowedConstants: Set<String> = []) throws -> FHIRPathExpressionPlan {
        let plan = try FHIRPathExpression.parse(source).plan
        let encoded = try plan.encoded()
        let decoded = try FHIRPathExpressionPlan.decodeVerified(encoded, expectedSHA256: digest(encoded), allowedConstants: allowedConstants)
        #expect(decoded == plan)
        #expect(try decoded.encoded() == encoded)
        #expect(try FHIRPathExpression.parse(source).plan.encoded() == encoded)
        return decoded
    }

    private static func assertEvaluation(
        _ source: String,
        context: FHIRPathEvaluationContext = .init(clock: clock),
        expected: [FHIRPathValue]
    ) throws {
        let plan = try roundTrip(source, allowedConstants: Set(context.constants.keys))
        #expect(try plan.evaluate(context: context) == expected)
        #expect(try FHIRPathExpression.evaluate(expression: source, context: context) == expected)
    }

    @Test
    func portableOperatorsAndLiterals() throws {
        try Self.assertEvaluation("(1 + 2 * 3 - 1) div 2 = 3 and -2.5 < 0", expected: [.boolean(true)])
        try Self.assertEvaluation("(1 | 'a' | 2.5).ofType(System.Integer)[0]", expected: [.integer(1)])
        try Self.assertEvaluation("((1 as Integer) is System.Integer) xor false", expected: [.boolean(true)])
        try Self.assertEvaluation("'a\\'b' & '\\n'", expected: [.string("a'b\n")])
        try Self.assertEvaluation("@2026-12-18 = @2026-12-18", expected: [.boolean(true)])
        try Self.assertEvaluation("2 'mg' + 3 'mg'", expected: [.quantity(value: 5, unit: "mg")])
        try Self.assertEvaluation("(1 | 2 | 3).intersect(2 | 4)", expected: [.integer(2)])
        try Self.assertEvaluation("2.9.truncate()", expected: [.integer(2)])
        try Self.assertEvaluation("'a b'.split(' ')", expected: [.string("a"), .string("b")])
    }

    @Test
    func releasedAudiogramPanelExpression() throws {
        // The released healthkit-audiogram-panel-1 snapshot expression, preserving exact bytes.
        let expression = """
        component.where(code.coding.where((system = 'http://loinc.org' and code in ('91375-6' | '91374-9' | '89024-4' | \
        '89025-1' | '91379-8' | '91378-0' | '89016-0' | '89017-8' | '91373-1' | '91372-3' | '89018-6' | '89019-4' | \
        '89020-2' | '89021-0' | '89022-8' | '89023-6' | '91377-2' | '91376-4' | '89026-9' | '89027-7' | '89028-5' | \
        '89029-3'))).empty()).all(value.ofType(Quantity).where(system = 'http://unitsofmeasure.org' and code = 'dB' and \
        value.exists()).exists()) and component.where(code.coding.where((system = 'http://loinc.org' and code in \
        ('91375-6' | '91374-9' | '89024-4' | '89025-1' | '91379-8' | '91378-0' | '89016-0' | '89017-8' | '91373-1' | \
        '91372-3' | '89018-6' | '89019-4' | '89020-2' | '89021-0' | '89022-8' | '89023-6' | '91377-2' | '91376-4' | \
        '89026-9' | '89027-7' | '89028-5' | '89029-3'))).empty() and extension.where(url = \
        'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url \
        = 'ear').value.first() = 'left').where(extension.where(url = \
        'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url \
        = 'frequency').value.first().value in (250 | 500 | 750 | 1000 | 1500 | 2000 | 3000 | 4000 | 5000 | 6000 | \
        8000)).empty() and component.where(extension.where(url = \
        'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url \
        = 'ear').value.first() = 'left').select(extension.where(url = \
        'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url \
        = 'frequency').value.first().value).isDistinct() and component.where(code.coding.where((system = \
        'http://loinc.org' and code in ('91375-6' | '91374-9' | '89024-4' | '89025-1' | '91379-8' | '91378-0' | \
        '89016-0' | '89017-8' | '91373-1' | '91372-3' | '89018-6' | '89019-4' | '89020-2' | '89021-0' | '89022-8' | \
        '89023-6' | '91377-2' | '91376-4' | '89026-9' | '89027-7' | '89028-5' | '89029-3'))).empty() and \
        extension.where(url = \
        'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url \
        = 'ear').value.first() = 'right').where(extension.where(url = \
        'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url \
        = 'frequency').value.first().value in (250 | 500 | 750 | 1000 | 1500 | 2000 | 3000 | 4000 | 5000 | 6000 | \
        8000)).empty() and component.where(extension.where(url = \
        'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url \
        = 'ear').value.first() = 'right').select(extension.where(url = \
        'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url \
        = 'frequency').value.first().value).isDistinct()
        """
        #expect(Self.digest(Data(expression.utf8)) == "2d845d50e58798cfe4486a7f1e0f59afd7346f9f55dcb42844781c94171867cf")
        let decibels = #","valueQuantity":{"value":25,"system":"http://unitsofmeasure.org","code":"dB"}"#
        let otherUnit = #","valueQuantity":{"value":25,"system":"http://unitsofmeasure.org","code":"Hz"}"#
        let text = #","valueString":"not a quantity""#

        func component(_ frequency: String, ear: String = "left", value: String? = nil) -> String {
            """
            {"code":{"text":"custom"},"extension":[{"url":"https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test",
            "extension":[{"url":"frequency","valueQuantity":{"value":\(frequency)}},{"url":"ear","valueCode":"\(ear)"}]}]\(value ?? decibels)}
            """
        }
        let plan = try Self.roundTrip(expression)
        func evaluate(_ components: [String], expected: Bool) throws {
            let json = """
            {"resourceType":"Observation","component":[\(components.joined(separator: ","))]}
            """
            let context = try FHIRPathEvaluationContext(focus: [Self.object(json)], clock: Self.clock)
            #expect(try plan.evaluate(context: context) == [.boolean(expected)])
            #expect(try FHIRPathExpression.evaluate(expression: expression, context: context) == [.boolean(expected)])
        }
        try evaluate([component("250.0001"), component("250.0004")], expected: true)
        try evaluate([component("128.003"), component("128.0030001")], expected: true)
        try evaluate([component("250.0")], expected: false)
        try evaluate([component("128.003"), component("128.003000")], expected: false)
        try evaluate([component("125"), component("125.0")], expected: false)
        try evaluate([component("125"), component("125.0", ear: "right")], expected: true)
        try evaluate([component("125", value: otherUnit)], expected: false)
        try evaluate([component("125", value: text)], expected: false)
        try evaluate([component("125", value: #","valueBoolean":true"#)], expected: false)
        try evaluate([component("125", value: "")], expected: false)
    }

    @Test
    func portableRepeatProjection() throws {
        let questionnaire = try Self.object(#"{"resourceType":"Questionnaire","item":[{"type":"group","item":[{"type":"string"}]}]}"#)
        let context = FHIRPathEvaluationContext(focus: [questionnaire], clock: Self.clock)
        // Guide 9979 qg-item-text-1 reaches the nested item, including after plan serialization.
        try Self.assertEvaluation("repeat(item).where(type != 'group').all(text.exists())", context: context, expected: [.boolean(false)])
    }

    @Test
    func focusConstantsAndNestedIteration() throws {
        let root = try Self.object(#"{"resourceType":"Bundle","id":"outer"}"#)
        let resource = try Self.object(#"{"resourceType":"QuestionnaireResponse","id":"response","status":"completed"}"#)
        let item = try Self.object(#"{"linkId":"item","answer":[{"valueInteger":3},{"valueInteger":5}]}"#)
        let context = FHIRPathEvaluationContext(
            focus: [item],
            constants: ["resource": [resource], "rootResource": [root], "context": [item]],
            clock: Self.clock
        )
        try Self.assertEvaluation(
            "answer.select(value + $index).where($this > 3).first()",
            context: context,
            expected: [.integer(6)]
        )
        try Self.assertEvaluation(
            "answer.all(%resource.status = 'completed' and %rootResource.id = 'outer' and %context.linkId = 'item')",
            context: context,
            expected: [.boolean(true)]
        )
        // Invocation arguments use the enclosing focus. Projection arguments receive the individual input item.
        try Self.assertEvaluation("answer.value.intersect(answer.where(value = 5).value)", context: context, expected: [.integer(5)])
        try Self.assertEvaluation(
            "answer.select((value | 9).select($index).count() + $index)",
            context: context,
            expected: [.integer(2), .integer(3)]
        )
    }

    @Test
    func quotedWhereAndDescendantsPreserveCacheDispatch() throws {
        let resource = try Self.object(#"{"item":[{"linkId":"a"},{"linkId":"b"}]}"#)
        let cache = FHIRPathDescendantsCache(constants: ["resource"])
        // Seed a distinct cache result to distinguish the optimized path from actual traversal.
        _ = cache.descendants(of: "resource") { [.object(.object(["linkId": .string("cached")]))] }
        var context = FHIRPathEvaluationContext(focus: [resource], constants: ["resource": [resource]], clock: Self.clock)
        context.descendants = cache
        try Self.assertEvaluation("%resource.descendants().where(linkId = 'a').linkId", context: context, expected: [])
        try Self.assertEvaluation("%resource.`descendants`().where(linkId = 'a').linkId", context: context, expected: [.string("a")])
        try Self.assertEvaluation("%resource.`descendants`().`where`(linkId = 'a').linkId", context: context, expected: [.string("a")])
        let quoted = try Self.roundTrip("%resource.descendants().`where`(linkId = 'cached')", allowedConstants: ["resource"])
        guard case .invocation(_, .function("where", _, false)) = quoted.root else {
            Issue.record("Quoted where lost its original spelling distinction")
            return
        }
        #expect(try quoted.evaluate(context: context) == [.object(.object(["linkId": .string("cached")]))])
    }

    @Test
    func parseRejectsIncompleteAndMalformedInput() throws {
        for source in ["1 2", "true )", "1 +", "1 #", "1 //comment\n @", "1 /* comment */ 2", "'unterminated"] {
            do {
                _ = try FHIRPathExpression.parse(source)
                Issue.record("Expected parsing to fail for \(source)")
            } catch FHIRPathEvaluationError.syntaxError {
                continue
            }
        }
        try Self.assertEvaluation("1 /* comment */ + 2 // tail\n", expected: [.integer(3)])
        #expect(try FHIRPathExpression.parse("1 + 2").plan.encoded() == FHIRPathExpression.parse("1 /* comment */ + 2").plan.encoded())
    }

    @Test
    func unknownSerializedPlanVersionFailsClosed() throws {
        let original = try Self.roundTrip("true")
        let data = try original.encoded()
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["version"] = FHIRPathExpressionPlan.formatVersion + 1
        let future = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: DecodingError.self) {
            try FHIRPathExpressionPlan.decodeVerified(future, expectedSHA256: Self.digest(future), allowedConstants: [])
        }
    }

    @Test
    func malformedPortablePlanFailsStaticCheck() throws {
        let plans = [
            FHIRPathExpressionPlan(root: .literal(.number("1x"))),
            FHIRPathExpressionPlan(root: .literal(.number("garbage"))),
            FHIRPathExpressionPlan(root: .literal(.quantity(number: "1x", unit: "'mg'"))),
            FHIRPathExpressionPlan(root: .literal(.quantity(number: "1", unit: "garbage"))),
            FHIRPathExpressionPlan(root: .literal(.string("'a'b'"))),
            FHIRPathExpressionPlan(root: .literal(.temporal("@T12garbage"))),
            FHIRPathExpressionPlan(root: .typeArgument("Integer")),
            FHIRPathExpressionPlan(root: .invocation(receiver: nil, operation: .function(
                name: "ofType", arguments: [.literal(.number("1"))], bareIdentifier: true
            )))
        ]
        for plan in plans {
            let bytes = try plan.encoded()
            #expect(throws: FHIRPathEvaluationError.self) {
                try FHIRPathExpressionPlan.decodeVerified(bytes, expectedSHA256: Self.digest(bytes), allowedConstants: [])
            }
        }
    }

    @Test
    func staticCheckVisitsLazyAndEmptyBranches() throws {
        let context = FHIRPathEvaluationContext(clock: Self.clock)
        let cases: [(String, [FHIRPathValue])] = [
            ("iif(true, 7, memberOf('example'))", [.integer(7)]),
            ("{}.all(unknownFunction())", [.boolean(true)]),
            ("{}.ofType(code)", []),
            ("iif(false, %missing, 4)", [.integer(4)]),
            ("'a'.length(1)", [.integer(1)]),
            ("iif(true, 1, $index)", [.integer(1)]),
            ("iif(true, 1, $total)", [.integer(1)])
        ]
        for (source, expected) in cases {
            let plan = try FHIRPathExpression.parse(source).plan
            #expect(try plan.evaluate(context: context) == expected)
            #expect(try FHIRPathExpression.evaluate(expression: source, context: context) == expected)
            #expect(throws: FHIRPathEvaluationError.self) {
                try plan.validateSupportedSyntax(allowedConstants: [])
            }
            let bytes = try plan.encoded()
            #expect(throws: FHIRPathEvaluationError.self) {
                try FHIRPathExpressionPlan.decodeVerified(bytes, expectedSHA256: Self.digest(bytes), allowedConstants: [])
            }
        }

        let unsupported = try FHIRPathExpression.parse("iif(false, 7, memberOf('example'))").plan
        do {
            _ = try unsupported.evaluate(context: context)
            Issue.record("Expected the reached unsupported call to fail")
        } catch FHIRPathEvaluationError.unsupportedFunction("memberOf") {
            // The same deferred argument now executes.
        }
        try Self.assertEvaluation("iif(true, 7, {}.first())", expected: [.integer(7)])
    }

    @Test
    func inheritedInvariantExpressions() throws {
        // The exact R4 snapshot expressions at guide 9979c5e1. These are expression fixtures over
        // the existing evaluator model. Native primitive metadata and profile selection are separate.
        let ele1 = "hasValue() or (children().count() > id.count())"
        let ext1 = "extension.exists() != value.exists()"
        let obs3 = "low.exists() or high.exists() or text.exists()"
        let obs6 = "dataAbsentReason.empty() or value.empty()"

        let cases: [(String, [(FHIRPathValue, Bool)])] = [
            (ele1, [
                (.string("final"), true),
                (try Self.object(#"{"id":"x"}"#), false),
                (try Self.object(#"{"extension":[{"url":"x","valueString":"y"}]}"#), true)
            ]),
            (ext1, [
                (try Self.object(#"{"url":"x","valueString":"y"}"#), true),
                (try Self.object(#"{"url":"x","extension":[{"url":"y","valueString":"z"}]}"#), true),
                (try Self.object(#"{"url":"x","valueString":"y","extension":[{"url":"z"}]}"#), false),
                (try Self.object(#"{"url":"x"}"#), false)
            ]),
            (obs3, [
                (try Self.object(#"{"low":{"value":1}}"#), true),
                (try Self.object(#"{"type":{"text":"normal"}}"#), false)
            ]),
            (obs6, [
                (try Self.object(#"{"resourceType":"Observation","valueQuantity":{"value":72}}"#), true),
                (try Self.object(#"{"resourceType":"Observation","dataAbsentReason":{"text":"absent"}}"#), true),
                (try Self.object(#"{"resourceType":"Observation","valueQuantity":{"value":72},"dataAbsentReason":{"text":"absent"}}"#), false)
            ])
        ]
        for (source, fixtures) in cases {
            for (focus, accepted) in fixtures {
                let context = FHIRPathEvaluationContext(focus: [focus], clock: Self.clock)
                try Self.assertEvaluation(source, context: context, expected: [.boolean(accepted)])
            }
        }
    }
}
