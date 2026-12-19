//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// An immutable, versioned expression representation produced by the FHIRPath parser.
/// A decoded plan can be evaluated without parsing source text or retaining an ANTLR tree.
/// The representation preserves operand structure so the evaluator controls focus and evaluation order.
public struct FHIRPathExpressionPlan: Equatable, Sendable {
    /// Version of the serialized expression representation.
    public static let formatVersion = 2

    public let version: Int
    let root: Node

    package init(root: Node) {
        self.version = Self.formatVersion
        self.root = root
    }

    /// Sorted JSON for generated artifacts and digest verification.
    public func encoded() throws -> Data {
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(Archive(version: version, root: root))
        try Task.checkCancellation()
        guard bytes.count <= FHIRPathPlanLimits.artifactBytes else {
            throw FHIRPathPlanLimits.exceeded("artifact byte")
        }
        return bytes
    }

    /// Evaluates using the same evaluator as a parsed dynamic expression.
    @available(iOS 18, macOS 15, watchOS 11, *)
    public func evaluate(context: FHIRPathEvaluationContext) throws -> [FHIRPathValue] {
        try FHIRPathEvaluator(context: context).evaluate(root, focus: context.focus)
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    package func evaluateBoolean(context: FHIRPathEvaluationContext) throws -> FHIRPathBoolean {
        try FHIRPathEvaluator.singletonBoolean(of: evaluate(context: context))
    }
}


extension FHIRPathExpressionPlan {
    struct Archive: Codable {
        let version: Int
        let root: Node

        init(version: Int, root: Node) {
            self.version = version
            self.root = root
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let version = try container.decode(Int.self, forKey: .version)
            guard version == FHIRPathExpressionPlan.formatVersion else {
                throw DecodingError.dataCorruptedError(
                    forKey: .version, in: container, debugDescription: "Unsupported FHIRPath expression plan version"
                )
            }
            self.version = version
            self.root = try container.decode(Node.self, forKey: .root)
        }
    }

    package indirect enum Node: Codable, Equatable, Sendable {
        case literal(Literal)
        case constant(String)
        case invocation(receiver: Node?, operation: Invocation)
        case parenthesized(Node)
        case indexer(receiver: Node, index: Node)
        case unary(operation: UnaryOperator, operand: Node)
        case binary(operation: BinaryOperator, lhs: Node, rhs: Node)
        case type(operation: TypeOperator, operand: Node, name: String)
        /// The type operand of `ofType()`, which the grammar parses as an expression.
        /// It is a type spelling for the evaluator and is never evaluated as a path.
        case typeArgument(String)
    }

    package enum Literal: Codable, Equatable, Sendable {
        case empty
        case boolean(Bool)
        // Retain token spellings, including numeric/temporal precision and the original string budget cost.
        case string(String)
        case number(String)
        case temporal(String)
        case quantity(number: String, unit: String)
    }

    package enum Invocation: Codable, Equatable, Sendable {
        case member(String)
        case function(name: String, arguments: [Node], bareIdentifier: Bool)
        case `this`
        case index
        case total
    }

    package enum UnaryOperator: String, Codable, Sendable {
        case plus = "+"
        case minus = "-"
    }

    package enum BinaryOperator: String, Codable, Sendable {
        case plus = "+"
        case minus = "-"
        case concatenate = "&"
        case multiply = "*"
        case divide = "/"
        case integerDivide = "div"
        case modulo = "mod"
        case union = "|"
        case less = "<"
        case lessOrEqual = "<="
        case greater = ">"
        case greaterOrEqual = ">="
        case equal = "="
        case notEqual = "!="
        case equivalent = "~"
        case notEquivalent = "!~"
        case memberOfCollection = "in"
        case contains
        case and
        case or
        case xor
        case implies
    }

    package enum TypeOperator: String, Codable, Sendable {
        case typeCheck = "is"
        case cast = "as"
    }
}
