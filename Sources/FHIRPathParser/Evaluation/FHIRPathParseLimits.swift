//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Antlr4
import FHIRPathRuntime


enum FHIRPathParseLimits {
    /// Estimate an upper bound on live grammar recursion along a branch, including the extra rules
    /// traversed by parenthesized expressions, function arguments and indexers. Flat postfix chains
    /// are separately bounded by the structure-token and expression-depth limits.
    private struct Nesting {
        private struct Scope {
            let closing: String
            var cost: Int
            var hasDisjunction = false
        }

        private var scopes = [Scope(closing: "", cost: 0)]
        private var total = 0

        mutating func consume(_ text: String) throws {
            switch text {
            case "(", "[":
                scopes.append(Scope(closing: text == "(" ? ")" : "]", cost: FHIRPathPlanLimits.parserScopeCost))
                total += FHIRPathPlanLimits.parserScopeCost
            case ")", "]":
                guard scopes.count > 1, scopes.last?.closing == text, let scope = scopes.popLast() else {
                    throw FHIRPathEvaluationError.syntaxError("unmatched expression delimiter")
                }
                total -= scope.cost
            case "," where scopes.count > 1:
                // Function arguments finish before the next argument starts. A comma in any other
                // location is invalid and the parser's bail strategy rejects it without recovering.
                total -= scopes[scopes.count - 1].cost - FHIRPathPlanLimits.parserScopeCost
                scopes[scopes.count - 1].cost = FHIRPathPlanLimits.parserScopeCost
                scopes[scopes.count - 1].hasDisjunction = false
            default:
                let scope = scopes.count - 1
                if text == "or" || text == "xor" {
                    // The grammar loops over this left-associative precedence tier. A right operand
                    // can add one live frame, while another disjunction in this scope extends the
                    // tree spine. The structure-token and tree-depth limits still bound that spine.
                    if !scopes[scope].hasDisjunction {
                        scopes[scope].hasDisjunction = true
                        scopes[scope].cost += 1
                        total += 1
                    }
                } else if FHIRPathParseLimits.operatorTokens.contains(text) {
                    scopes[scope].cost += 1
                    total += 1
                }
            }
            guard total <= FHIRPathPlanLimits.parserNestingCost else {
                throw FHIRPathPlanLimits.exceeded("parser nesting")
            }
        }

        func finish() throws {
            guard scopes.count == 1 else {
                throw FHIRPathEvaluationError.syntaxError("unclosed expression delimiter")
            }
        }
    }

    /// Conservative bounds on tokens that can introduce recursive grammar calls or extend a parse-tree spine.
    /// Count the original lexer tokens, including hidden-channel tokens in the total token limit.
    private static let recursionTokens: Set<String> = ["(", "[", "+", "-"]
    private static let structureTokens = recursionTokens.union([
        ".", "*", "/", "div", "mod", "&", "is", "as", "|", "<=", "<", ">", ">=", "=", "~", "!=", "!~",
        "in", "contains", "and", "or", "xor", "implies"
    ])
    private static let operatorTokens = structureTokens.subtracting(["(", "[", "."])

    static func tokenize(_ lexer: FHIRPathLexer) throws -> [Token] {
        var result: [Token] = []
        var recursionCount = 0
        var structureCount = 0
        var nesting = Nesting()
        while true {
            try Task.checkCancellation()
            let token = try lexer.nextToken()
            if token.getType() == FHIRPathParser.Tokens.EOF.rawValue {
                try nesting.finish()
                result.append(token)
                return result
            }
            guard result.count < FHIRPathPlanLimits.tokens else {
                throw FHIRPathPlanLimits.exceeded("token")
            }
            if token.getChannel() == CommonToken.DEFAULT_CHANNEL, let text = token.getText() {
                try nesting.consume(text)
                if recursionTokens.contains(text) {
                    recursionCount += 1
                    guard recursionCount <= FHIRPathPlanLimits.parserRecursionTokens else {
                        throw FHIRPathPlanLimits.exceeded("parser recursion token")
                    }
                }
                if structureTokens.contains(text) {
                    structureCount += 1
                    guard structureCount <= FHIRPathPlanLimits.parserStructureTokens else {
                        throw FHIRPathPlanLimits.exceeded("parser structure token")
                    }
                }
            }
            result.append(token)
        }
    }

    /// Walk the entire grammar tree iteratively before lowering. Even a subtree whose text will be copied
    /// rather than evaluated (such as an `ofType` argument) must fit the same expression depth bound.
    static func checkTree(_ root: FHIRPathParser.ExpressionContext) throws {
        struct Frame {
            let node: any Tree
            let treeDepth: Int
            let expressionDepth: Int
        }

        var pending = [Frame(node: root, treeDepth: 1, expressionDepth: 1)]
        var count = 0
        while let frame = pending.popLast() {
            try Task.checkCancellation()
            count += 1
            guard count <= FHIRPathPlanLimits.parseTreeNodes else {
                throw FHIRPathPlanLimits.exceeded("parse tree node")
            }
            guard frame.treeDepth <= FHIRPathPlanLimits.parseTreeDepth, frame.expressionDepth <= FHIRPathPlanLimits.depth else {
                throw FHIRPathPlanLimits.exceeded("depth")
            }
            let childCount = frame.node.getChildCount()
            guard childCount <= FHIRPathPlanLimits.parseTreeNodes - count - pending.count else {
                throw FHIRPathPlanLimits.exceeded("parse tree node")
            }
            for index in 0..<childCount {
                guard let child = frame.node.getChild(index) else {
                    throw FHIRPathEvaluationError.malformedExpression("missing parse tree child")
                }
                let depth = frame.expressionDepth + (child is FHIRPathParser.ExpressionContext ? 1 : 0)
                pending.append(Frame(node: child, treeDepth: frame.treeDepth + 1, expressionDepth: depth))
            }
        }
    }
}
