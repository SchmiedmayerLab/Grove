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
struct FHIRPathPlanLimitsTests {
    private static let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 1_700_000_000), timeZone: FHIRPathCalendar.utc)

    private static func checkLimit(_ name: String, _ operation: () throws -> Void) throws {
        do {
            try operation()
            Issue.record("Expected \(name) limit refusal")
        } catch FHIRPathEvaluationError.unsupported(let reason) {
            #expect(reason == "FHIRPath expression plan \(name) limit exceeded")
        }
    }

    private static func load(_ plan: FHIRPathExpressionPlan) throws -> FHIRPathExpressionPlan {
        let data = try plan.encoded()
        return try FHIRPathExpressionPlan.decodeVerified(data, expectedSHA256: FHIRPathExpressionPlanTests.digest(data), allowedConstants: [])
    }

    @Test
    func sourceAndHiddenTokenBoundaries() throws {
        let source = "true" + String(repeating: " ", count: FHIRPathPlanLimits.sourceBytes - 4)
        _ = try FHIRPathExpression.parse(source)
        try Self.checkLimit("source byte") { _ = try FHIRPathExpression.parse(source + " ") }

        let comments = String(repeating: "/*x*/", count: FHIRPathPlanLimits.tokens - 1)
        _ = try FHIRPathExpression.parse(comments + "true")
        try Self.checkLimit("token") { _ = try FHIRPathExpression.parse(comments + "/*x*/true") }
    }

    @Test
    func parserRecursionAndStructureBoundaries() throws {
        // Wide calls separate the parser's conservative limits from the plan depth limit.
        func expression(_ piece: String, count: Int) -> String {
            "unknown(" + Array(repeating: piece, count: count).joined(separator: ",") + ")"
        }
        _ = try FHIRPathExpression.parse(expression("1+1", count: FHIRPathPlanLimits.parserRecursionTokens - 1))
        try Self.checkLimit("parser recursion token") {
            _ = try FHIRPathExpression.parse(expression("1+1", count: FHIRPathPlanLimits.parserRecursionTokens))
        }
        _ = try FHIRPathExpression.parse(expression("1|1", count: FHIRPathPlanLimits.parserStructureTokens - 1))
        try Self.checkLimit("parser structure token") {
            _ = try FHIRPathExpression.parse(expression("1|1", count: FHIRPathPlanLimits.parserStructureTokens))
        }
    }

    @Test
    func flatQuestionnaireDisjunctionFitsWithoutRaisingDepth() throws {
        let filters = (0..<48).map { "linkId='p\($0).q1'" }.joined(separator: " or ")
        let source = "%resource.descendants().where(\(filters)).answer.value.where(code='yes').exists()"
        let plan = try FHIRPathExpression.parse(source).plan
        try plan.validateSupportedSyntax(allowedConstants: ["resource"])

        let overDepth = Array(repeating: "true", count: FHIRPathPlanLimits.depth + 1).joined(separator: " or ")
        try Self.checkLimit("depth") { _ = try FHIRPathExpression.parse(overDepth) }
    }

    @Test
    func parseOnlyDepthAndNodeBoundaries() throws {
        let spine = "a" + String(repeating: ".a", count: FHIRPathPlanLimits.depth - 1)
        _ = try FHIRPathExpression.parse(spine)
        try Self.checkLimit("depth") { _ = try FHIRPathExpression.parse(spine + ".a") }
        // The lowering treats this subtree as a type spelling, but it still has to pass the grammar tree bound.
        try Self.checkLimit("depth") { _ = try FHIRPathExpression.parse("{}.ofType(\(spine))") }
        try Self.checkLimit("depth") {
            _ = try FHIRPathExpression.parse(String(repeating: "-", count: FHIRPathPlanLimits.depth) + "1")
        }
        let longSpine = "a" + String(repeating: ".a", count: FHIRPathPlanLimits.parserStructureTokens)
        try Self.checkLimit("depth") { _ = try FHIRPathExpression.parse(longSpine) }
        try Self.checkLimit("parser structure token") { _ = try FHIRPathExpression.parse(longSpine + ".a") }
        let nesting = FHIRPathPlanLimits.parserNestingCost / FHIRPathPlanLimits.parserScopeCost
        let nested = String(repeating: "(", count: nesting) + "1" + String(repeating: ")", count: nesting)
        _ = try FHIRPathExpression.parse(nested)
        try Self.checkLimit("parser nesting") { _ = try FHIRPathExpression.parse("(\(nested))") }
        let unaryCount = FHIRPathPlanLimits.parserNestingCost - nesting * FHIRPathPlanLimits.parserScopeCost
        let nestedCalls = String(repeating: "unknown(", count: nesting) + String(repeating: "-", count: unaryCount) + "1"
        let close = String(repeating: ")", count: nesting)
        _ = try FHIRPathExpression.parse(nestedCalls + close)
        try Self.checkLimit("parser nesting") { _ = try FHIRPathExpression.parse("-" + nestedCalls + close) }
        // The old preflight admitted this shape and the ANTLR call stack overflowed on a Swift task.
        let adversarial = String(repeating: "(", count: FHIRPathPlanLimits.parserRecursionTokens) + "1"
        try Self.checkLimit("parser nesting") {
            _ = try FHIRPathExpression.parse(adversarial + String(repeating: ")", count: FHIRPathPlanLimits.parserRecursionTokens))
        }

        let nodes = Array(repeating: "1", count: FHIRPathPlanLimits.nodes - 1).joined(separator: ",")
        _ = try FHIRPathExpression.parse("unknown(\(nodes))")
        try Self.checkLimit("node") { _ = try FHIRPathExpression.parse("unknown(\(nodes),1)") }
    }

    @Test
    func checkedArtifactIdentityAndCanonicalBytes() throws {
        let original = try FHIRPathExpression.parse("true").plan.encoded()
        let substitute = try FHIRPathExpression.parse("false").plan.encoded()
        #expect(throws: FHIRPathEvaluationError.self) {
            try FHIRPathExpressionPlan.decodeVerified(substitute, expectedSHA256: FHIRPathExpressionPlanTests.digest(original), allowedConstants: [])
        }
        let padded = original + Data("\n".utf8)
        #expect(throws: FHIRPathEvaluationError.self) {
            try FHIRPathExpressionPlan.decodeVerified(padded, expectedSHA256: FHIRPathExpressionPlanTests.digest(padded), allowedConstants: [])
        }
        // Even a digest-bound duplicate field must not decode as the canonical generated artifact.
        var duplicate = try #require(String(data: original, encoding: .utf8))
        duplicate.insert(contentsOf: "\"version\":\(FHIRPathExpressionPlan.formatVersion),", at: duplicate.index(after: duplicate.startIndex))
        let duplicateData = Data(duplicate.utf8)
        #expect(throws: FHIRPathEvaluationError.self) {
            try FHIRPathExpressionPlan.decodeVerified(
                duplicateData, expectedSHA256: FHIRPathExpressionPlanTests.digest(duplicateData), allowedConstants: []
            )
        }
        let malformed = FHIRPathExpressionPlan(root: .literal(.number("1x")))
        #expect(throws: FHIRPathEvaluationError.self) {
            try malformed.evaluate(context: .init(clock: Self.clock))
        }
    }

    @Test
    func artifactByteAndJSONNestingLimits() throws {
        let large = Data(repeating: 32, count: FHIRPathPlanLimits.artifactBytes + 1)
        try Self.checkLimit("artifact byte") {
            _ = try FHIRPathExpressionPlan.decodeVerified(large, expectedSHA256: FHIRPathExpressionPlanTests.digest(large), allowedConstants: [])
        }
        let oversizedToken = FHIRPathExpressionPlan(root: .literal(.string(
            "'" + String(repeating: "a", count: FHIRPathPlanLimits.sourceBytes) + "'"
        )))
        try Self.checkLimit("token byte") { _ = try Self.load(oversizedToken) }
        let exactDepth = FHIRPathPlanLimits.jsonDepth
        let exactNested = Data((String(repeating: "[", count: exactDepth) + String(repeating: "]", count: exactDepth)).utf8)
        // This bounded JSON is structurally parseable but is not a plan envelope.
        #expect(throws: DecodingError.self) {
            try FHIRPathExpressionPlan.decodeVerified(
                exactNested, expectedSHA256: FHIRPathExpressionPlanTests.digest(exactNested), allowedConstants: []
            )
        }
        let depth = FHIRPathPlanLimits.jsonDepth + 1
        let nested = Data((String(repeating: "[", count: depth) + String(repeating: "]", count: depth)).utf8)
        try Self.checkLimit("JSON structure") {
            _ = try FHIRPathExpressionPlan.decodeVerified(nested, expectedSHA256: FHIRPathExpressionPlanTests.digest(nested), allowedConstants: [])
        }
        let count = FHIRPathPlanLimits.jsonContainers + 1
        let wide = Data(("[" + Array(repeating: "{}", count: count).joined(separator: ",") + "]").utf8)
        try Self.checkLimit("JSON structure") {
            _ = try FHIRPathExpressionPlan.decodeVerified(wide, expectedSHA256: FHIRPathExpressionPlanTests.digest(wide), allowedConstants: [])
        }
    }

    @Test
    func decodedAndStaticDepthBoundaries() throws {
        var node = FHIRPathExpressionPlan.Node.literal(.boolean(true))
        for _ in 1..<FHIRPathPlanLimits.depth {
            node = .parenthesized(node)
        }
        let plan = try Self.load(.init(root: node))
        #expect(try plan.evaluate(context: .init(clock: Self.clock)) == [.boolean(true)])
        let extra = FHIRPathExpressionPlan(root: .parenthesized(node))
        try Self.checkLimit("depth") { _ = try Self.load(extra) }
        try Self.checkLimit("depth") { try extra.validateSupportedSyntax(allowedConstants: []) }
    }

    @Test
    func decodedAndStaticNodeBoundaries() throws {
        func tree(_ leaves: Int) -> FHIRPathExpressionPlan.Node {
            if leaves == 1 {
                return .literal(.number("1"))
            }
            let middle = leaves / 2
            return .binary(operation: .union, lhs: tree(middle), rhs: tree(leaves - middle))
        }
        let node = FHIRPathExpressionPlan.Node.parenthesized(tree(FHIRPathPlanLimits.nodes / 2))
        _ = try Self.load(.init(root: node))
        let extra = FHIRPathExpressionPlan(root: .parenthesized(node))
        try Self.checkLimit("node") { _ = try Self.load(extra) }
        try Self.checkLimit("node") { try extra.validateSupportedSyntax(allowedConstants: []) }
    }

    @Test
    func cancellationAcrossCompilerAndLoader() async throws {
        let plan = try FHIRPathExpression.parse("true").plan
        let data = try plan.encoded()
        let digest = FHIRPathExpressionPlanTests.digest(data)
        let operations: [@Sendable () throws -> Void] = [
            { _ = try FHIRPathExpression.parse("true") },
            { _ = try FHIRPathExpressionPlan.decodeVerified(data, expectedSHA256: digest, allowedConstants: []) },
            { try plan.validateSupportedSyntax(allowedConstants: []) },
            { _ = try plan.encoded() }
        ]
        for operation in operations {
            let child = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                do {
                    try operation()
                    return false
                } catch is CancellationError {
                    return true
                }
            }
            #expect(try await child.value)
        }
        let child = Task {
            let budget = FHIRPathPlanBudget()
            try budget.enter()
            defer { budget.leave() }
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try budget.enter()
                return false
            } catch is CancellationError {
                return true
            }
        }
        #expect(try await child.value)
    }
}
