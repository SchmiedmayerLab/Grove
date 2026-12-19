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
struct FHIRPathSplitTests {
    private static let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 1_700_000_000), timeZone: FHIRPathCalendar.utc)

    private func evaluate(_ expression: String, focus: [FHIRPathValue] = [], constants: [String: [FHIRPathValue]] = [:]) throws -> [FHIRPathValue] {
        try FHIRPathExpression.evaluate(expression: expression, context: .init(focus: focus, constants: constants, clock: Self.clock))
    }

    @Test
    func literalSeparatorsPreserveFields() throws {
        #expect(try evaluate("'[x]a[x][x]b[x]'.split('[x]')") == ["", "a", "", "b", ""].map(FHIRPathValue.string))
        #expect(try evaluate("'aaa'.split('aa')") == [.string(""), .string("a")])
        #expect(try evaluate("'a.b.a'.split('.')") == [.string("a"), .string("b"), .string("a")])
        #expect(try evaluate("'abc'.split('abcd')") == [.string("abc")])
        #expect(try evaluate("'a,b'.split($this)", focus: [.string(",")]) == [.string("a"), .string("b")])
    }

    @Test
    func emptyStringsAndCollections() throws {
        #expect(try evaluate("{}.split(',')").isEmpty)
        do {
            _ = try evaluate("{}.split(unknownFunction())")
            Issue.record("Expected the unsupported separator expression to propagate")
        } catch FHIRPathEvaluationError.unsupportedFunction("unknownFunction") {
        }
        #expect(try evaluate("'abc'.split({})").isEmpty)
        #expect(try evaluate("''.split(',')") == [.string("")])
        #expect(try evaluate("''.split('')") == [.string("")])
        #expect(try evaluate("'abc'.split('')") == [.string("a"), .string("b"), .string("c")])
        #expect(try evaluate("'a,b'.repeat($this.split(','))") == [.string("a"), .string("b")])
    }

    @Test
    func unicodeScalarBoundaries() throws {
        let text = "e\u{301}🔥é"
        let focus = [FHIRPathValue.string(text)]
        #expect(try evaluate("split('')", focus: focus) == ["e", "\u{301}", "🔥", "é"].map(FHIRPathValue.string))
        #expect(try evaluate("split('é')", focus: focus) == [.string("e\u{301}🔥"), .string("")])
        let fields = try evaluate("split(%separator)", focus: focus, constants: ["separator": [.string("\u{301}")]])
        #expect(fields == [.string("e"), .string("🔥é")])
        #expect(try evaluate("split('\u{301}')", focus: focus) == fields)
        #expect(try evaluate("'🔥a🔥'.split('🔥')") == [.string(""), .string("a"), .string("")])
    }

    @Test(arguments: ["{}.split()", "'a'.split('a', 'b')"])
    func invalidArity(expression: String) throws {
        do {
            _ = try evaluate(expression)
            Issue.record("Expected one separator")
        } catch FHIRPathEvaluationError.malformedExpression {
        }
    }

    @Test(arguments: ["1.split(',')", "'a'.split(false)", "('a' | 'b').split(',')", "'a'.split(',' | '.')"])
    func invalidOperands(expression: String) throws {
        do {
            _ = try evaluate(expression)
            Issue.record("Expected singleton strings")
        } catch FHIRPathEvaluationError.typeMismatch {
        }
    }

    @Test
    func completeFrames() throws {
        // sensor-complete-frames-1 applies to SampledData on the observation and on ECG components.
        let rule = "data.split(' ').count() >= dimensions.toInteger() * 2 and data.split(' ').count() mod dimensions.toInteger() = 0"
        func check(_ data: String, dimensions: Int) throws -> [FHIRPathValue] {
            let sample = FHIRPathNode.object(["data": .string(data), "dimensions": .number(Decimal(dimensions))])
            return try evaluate(rule, focus: [.object(sample)])
        }
        #expect(try check("1 -2.5 3 4", dimensions: 2) == [.boolean(true)])
        #expect(try check("1 2", dimensions: 2) == [.boolean(false)])
        #expect(try check("1 2 3", dimensions: 2) == [.boolean(false)])
        #expect(try check("1 2 3 4 5", dimensions: 2) == [.boolean(false)])
        #expect(try check("1 2", dimensions: 1) == [.boolean(true)])
        #expect(try check("1", dimensions: 1) == [.boolean(false)])

        // Frame counting preserves empty fields. The separate sensor-inline-data-1 rule rejects them.
        let grammar = "data.exists() and data.matches('^-?(0|[1-9][0-9]*)([.][0-9]+)?( -?(0|[1-9][0-9]*)([.][0-9]+)?)*$')"
        #expect(try check("1  2 3", dimensions: 2) == [.boolean(true)])
        #expect(try evaluate(grammar, focus: [.object(.object(["data": .string("1  2 3")]))]) == [.boolean(false)])
    }

    @Test
    func exactRepeatLimit() throws {
        let expression = "{}.repeat($this).count() + %text.split(%separator).count()"
        // Input, comparisons and copied bytes cost 999,996. One field and a three-byte separator use the rest.
        let text = FHIRPathValue.string(String(repeating: "x", count: 333_332))
        #expect(try evaluate(expression, constants: ["text": [text], "separator": [.string("火")]]) == [.integer(1)])
        do {
            _ = try evaluate(expression, constants: ["text": [text], "separator": [.string("🔥")]])
            Issue.record("Expected the extra UTF-8 byte to exceed the limit")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func emptyFieldsConsumeSharedBudget() throws {
        // With seven units left, two delimiters, two comparisons and the separator leave room for only two fields.
        let expression = "{}.repeat($this).count() + %pad.substring(0).length() + %text.split(%separator).count()"
        let pad = FHIRPathValue.string(String(repeating: "x", count: 999_993))
        let constants: [String: [FHIRPathValue]] = ["pad": [pad], "text": [.string(",,")], "separator": [.string(",")]]
        do {
            _ = try evaluate(expression, constants: constants)
            Issue.record("Expected the trailing empty field to exceed the limit")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func longRepeatedPrefixWithoutRepeat() throws {
        let prefix = String(repeating: "a", count: 16_384)
        let separator = prefix + "b"
        let leading = String(repeating: "a", count: 262_144)
        let text = leading + separator + separator + prefix
        let fields = try evaluate("split(%separator)", focus: [.string(text)], constants: ["separator": [.string(separator)]])
        #expect(fields == [.string(leading), .string(""), .string(prefix)])
    }

    @Test
    func multiScalarBudgetBoundary() throws {
        let expression = "{}.repeat($this).count() + %pad.substring(0).length() + %text.split(%separator).count()"
        func count(padding: Int) throws -> [FHIRPathValue] {
            try evaluate(expression, constants: [
                "pad": [.string(String(repeating: "x", count: padding))],
                "text": [.string("aaaaab")],
                "separator": [.string("aaab")]
            ])
        }
        // 10 input bytes, 8 table entries, 5 prefix and 8 scan comparisons, 2 fields and 2 copied bytes.
        #expect(try count(padding: 999_965) == [.integer(999_967)])
        do {
            _ = try count(padding: 999_966)
            Issue.record("Expected the prefix and scan work to share the limit")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func repeatedPrefixWorkIsBounded() throws {
        let separator = String(repeating: "a", count: 1024) + "b"
        let expression = "%text.split(%separator.repeat($this))"
        let small = FHIRPathValue.string(String(repeating: "a", count: 2048))
        #expect(try evaluate(expression, constants: ["text": [small], "separator": [.string(separator)]]) == [small])
        // The larger case costs nearly two comparisons per scalar plus input and copied output.
        let large = FHIRPathValue.string(String(repeating: "a", count: 262_144))
        do {
            _ = try evaluate(expression, constants: ["text": [large], "separator": [.string(separator)]])
            Issue.record("Expected the separator's repeat to bound partial matches")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }

    @Test
    func emptySeparatorChargesScalarOutput() throws {
        let text = String(repeating: "🔥", count: 112_000)
        do {
            _ = try evaluate("{}.repeat($this).count() + %text.split('').count()", constants: ["text": [.string(text)]])
            Issue.record("Expected repeat to charge each scalar and its bytes")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }
}
