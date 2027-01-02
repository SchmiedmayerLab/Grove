//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif


/// Identifies bytes inside JSON string tokens for the nonrecursive structure limit scan.
private enum JSONStringState {
    case outside, inside, escaped

    mutating func consume(_ byte: UInt8) -> Bool {
        switch self {
        case .outside:
            guard byte == 34 else {
                return false
            }
            self = .inside
        case .inside:
            if byte == 92 {
                self = .escaped
            } else if byte == 34 {
                self = .outside
            }
        case .escaped:
            self = .inside
        }
        return true
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRPathExpressionPlan {
    /// Loads a canonical generated plan. Supply the expected lowercase SHA-256 from the trusted artifact
    /// inventory that binds the plan bytes to its source, profile and rule identity.
    /// Static loading requires whole-tree syntax support. The dynamic parser retains its lazy behavior.
    public static func decodeVerified(
        _ data: Data,
        expectedSHA256: String,
        allowedConstants: Set<String>
    ) throws -> Self {
        try Task.checkCancellation()
        guard data.count <= FHIRPathPlanLimits.artifactBytes else {
            throw FHIRPathPlanLimits.exceeded("artifact byte")
        }
        guard expectedSHA256.utf8.prefix(65).count == 64,
              expectedSHA256 == SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() else {
            throw FHIRPathEvaluationError.malformedExpression("expression plan artifact digest mismatch")
        }
        try checkJSONBounds(data)
        let decoder = JSONDecoder()
        decoder.userInfo[FHIRPathPlanBudget.decoderKey] = FHIRPathPlanBudget()
        let archive = try decoder.decode(Archive.self, from: data)
        try Task.checkCancellation()
        let plan = Self(root: archive.root)
        try plan.validateSupportedSyntax(allowedConstants: allowedConstants)
        // Reject duplicate keys, ignored fields and alternative representations of the same decoded value.
        guard try plan.encoded() == data else {
            throw FHIRPathEvaluationError.malformedExpression("expression plan is not canonical")
        }
        return plan
    }

    /// Bound the input before Foundation's JSON decoder materializes its structure. Only braces/brackets
    /// outside strings affect these limits; the decoder remains responsible for JSON grammar validation.
    private static func checkJSONBounds(_ data: Data) throws {
        var depth = 0
        var containers = 0
        var stringState = JSONStringState.outside
        for (index, byte) in data.enumerated() {
            if index.isMultiple(of: 256) {
                try Task.checkCancellation()
            }
            if stringState.consume(byte) {
                continue
            }
            switch byte {
            case 123, 91:
                depth += 1
                containers += 1
                guard depth <= FHIRPathPlanLimits.jsonDepth, containers <= FHIRPathPlanLimits.jsonContainers else {
                    throw FHIRPathPlanLimits.exceeded("JSON structure")
                }
            case 125, 93:
                guard depth > 0 else {
                    throw FHIRPathEvaluationError.malformedExpression("invalid expression plan JSON structure")
                }
                depth -= 1
            default:
                break
            }
        }
        try Task.checkCancellation()
        guard depth == 0, stringState == .outside else {
            throw FHIRPathEvaluationError.malformedExpression("invalid expression plan JSON structure")
        }
    }
}


extension FHIRPathPlanBudget {
    static let decoderKey: CodingUserInfoKey = {
        guard let key = CodingUserInfoKey(rawValue: "org.grovealliance.fhirpath.plan-budget") else {
            preconditionFailure("invalid plan budget key")
        }
        return key
    }()
}


extension FHIRPathExpressionPlan.Node {
    private enum CaseKey: String, CodingKey {
        case literal, constant, invocation, parenthesized, indexer, unary, binary, type, typeArgument
    }

    private enum FieldKey: String, CodingKey {
        case value = "_0"
        case receiver, operation, index, operand, lhs, rhs, name
    }

    /// Charge before decoding each recursive node, including nodes in lazy function arguments.
    package init(from decoder: any Decoder) throws {
        guard let budget = decoder.userInfo[FHIRPathPlanBudget.decoderKey] as? FHIRPathPlanBudget else {
            throw FHIRPathEvaluationError.malformedExpression("missing bounded plan decoder")
        }
        try budget.enter()
        defer { budget.leave() }
        let container = try decoder.container(keyedBy: CaseKey.self)
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw FHIRPathEvaluationError.malformedExpression("invalid expression plan node")
        }
        let fields = try container.nestedContainer(keyedBy: FieldKey.self, forKey: key)
        self = try Self.decode(key, fields: fields)
    }

    private static func decode(_ key: CaseKey, fields: KeyedDecodingContainer<FieldKey>) throws -> Self {
        switch key {
        case .literal:
            return try .literal(fields.decode(FHIRPathExpressionPlan.Literal.self, forKey: .value))
        case .constant:
            return try .constant(fields.decode(String.self, forKey: .value))
        case .invocation:
            return try .invocation(
                receiver: fields.decodeIfPresent(Self.self, forKey: .receiver),
                operation: fields.decode(FHIRPathExpressionPlan.Invocation.self, forKey: .operation)
            )
        case .parenthesized:
            return try .parenthesized(fields.decode(Self.self, forKey: .value))
        case .indexer:
            return try .indexer(receiver: fields.decode(Self.self, forKey: .receiver), index: fields.decode(Self.self, forKey: .index))
        case .unary:
            return try .unary(
                operation: fields.decode(FHIRPathExpressionPlan.UnaryOperator.self, forKey: .operation),
                operand: fields.decode(Self.self, forKey: .operand)
            )
        case .binary:
            return try .binary(
                operation: fields.decode(FHIRPathExpressionPlan.BinaryOperator.self, forKey: .operation),
                lhs: fields.decode(Self.self, forKey: .lhs),
                rhs: fields.decode(Self.self, forKey: .rhs)
            )
        case .type:
            return try .type(
                operation: fields.decode(FHIRPathExpressionPlan.TypeOperator.self, forKey: .operation),
                operand: fields.decode(Self.self, forKey: .operand),
                name: fields.decode(String.self, forKey: .name)
            )
        case .typeArgument:
            return try .typeArgument(fields.decode(String.self, forKey: .value))
        }
    }
}
