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
struct FHIRPathIntersectTests {
    private static let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 1_700_000_000), timeZone: FHIRPathCalendar.utc)

    private func evaluate(_ expression: String, focus: [FHIRPathValue] = [], constants: [String: [FHIRPathValue]] = [:]) throws -> [FHIRPathValue] {
        try FHIRPathExpression.evaluate(expression: expression, context: .init(focus: focus, constants: constants, clock: Self.clock))
    }

    @Test
    func distinctMatchesPreserveFirstRepresentation() throws {
        let left: [FHIRPathValue] = [.integer(1), .decimal(1), .integer(1), .string("1"), .boolean(true), .decimal(2)]
        let right: [FHIRPathValue] = [.integer(2), .decimal(1), .decimal(1)]
        #expect(try evaluate("intersect(%other)", focus: left, constants: ["other": right]) == [.integer(1), .decimal(2)])
        #expect(try evaluate("('A' | 'a').intersect('a' | 'b')") == [.string("a")])
        #expect(try evaluate("@2026-01.intersect(@2026-01-15)").isEmpty)
    }

    @Test
    func emptyAndEnclosingFocus() throws {
        #expect(try evaluate("{}.intersect(1)").isEmpty)
        #expect(try evaluate("1.intersect({})").isEmpty)
        #expect(try evaluate("(1 | 2).intersect($this)", focus: [.integer(2)]) == [.integer(2)])
        #expect(try evaluate("(1 | 2).select((2 | 3).intersect($this))") == [.integer(2)])
    }

    @Test(arguments: [true, false])
    func observationComponentCoding(matches: Bool) throws {
        let coding = #"{"system":"urn:test","code":"a"}"#
        let other = #"{"system":"urn:other","code":"a"}"#
        let json = """
        {"resourceType":"Observation","valueInteger":1,"code":{"coding":[\(coding)]},
         "component":[{"code":{"coding":[\(other),\(matches ? coding : other)]}}]}
        """
        let resource = FHIRPathValue.object(try FHIRPathNode(jsonData: Data(json.utf8)))
        let rule = "value.empty() or component.code.where(coding.intersect(%resource.code.coding).exists()).empty()"
        #expect(try evaluate(rule, focus: [resource], constants: ["resource": [resource]]) == [.boolean(!matches)])
    }

    @Test(arguments: ["{}.intersect()", "1.intersect(1, 2)"])
    func invalidArity(expression: String) throws {
        do {
            _ = try evaluate(expression)
            Issue.record("Expected malformed intersect() arity")
        } catch FHIRPathEvaluationError.malformedExpression {
        }
    }

    @Test
    func emptyReceiverStillEvaluatesArgument() throws {
        do {
            _ = try evaluate("{}.intersect(unknownFunction())")
            Issue.record("Expected the unsupported argument to propagate")
        } catch FHIRPathEvaluationError.unsupportedFunction("unknownFunction") {
        }
    }

    @Test
    func argumentActivatesSharedComparisonLimit() throws {
        let values = (0..<1024).map(FHIRPathValue.integer)
        #expect(try evaluate("1.repeat($this).intersect(1.0)") == [.integer(1)])
        // Membership and duplicate checks together require 1024 squared comparisons.
        do {
            _ = try evaluate("intersect(%other.combine({}.repeat($this)))", focus: values, constants: ["other": values])
            Issue.record("Expected shared repeat() work limit")
        } catch FHIRPathEvaluationError.unsupported("repeat() work limit exceeded") {
        }
    }
}
