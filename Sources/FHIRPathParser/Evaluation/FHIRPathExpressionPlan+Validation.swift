//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRPathExpressionPlan {
    /// Checks the entire tree for supported evaluator syntax, including inactive projections and branches.
    /// A successful check does not establish FHIR datatype, occurrence or profile validation coverage.
    /// Dynamic questionnaire evaluation retains its evaluation-time error and laziness behavior.
    public func validateSupportedSyntax(allowedConstants: Set<String>) throws {
        try root.validate(allowedConstants: allowedConstants, inIteration: false, budget: FHIRPathPlanBudget())
        try Task.checkCancellation()
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRPathExpressionPlan.Node {
    /// The checked signatures for the existing function dispatcher. New function implementations can extend this list
    /// once their evaluation contract has been reviewed. A known signature is necessary for static execution.
    private static func parameterCounts(for name: String) throws -> ClosedRange<Int> {
        switch name {
        case "empty", "allTrue", "anyTrue", "allFalse", "anyFalse", "count", "distinct", "isDistinct", "hasValue",
             "first", "last", "tail", "single", "children", "descendants", "toInteger", "toDecimal", "toBoolean", "toString",
             "not", "length", "upper", "lower", "trim", "abs", "sum", "min", "max", "avg", "today", "now", "timeOfDay", "weight", "truncate":
            return 0...0
        case "exists", "join", "round":
            return 0...1
        case "where", "all", "select", "extension", "ofType", "skip", "take", "repeat", "intersect", "combine", "union",
             "startsWith", "endsWith", "contains", "indexOf", "matches", "split":
            return 1...1
        case "substring", "trace":
            return 1...2
        case "replace":
            return 2...2
        case "iif":
            return 2...3
        default:
            throw FHIRPathEvaluationError.unsupportedFunction(name)
        }
    }

    fileprivate func validate(allowedConstants: Set<String>, inIteration: Bool, budget: FHIRPathPlanBudget) throws {
        try budget.enter()
        defer { budget.leave() }
        switch self {
        case .literal(let literal):
            try literal.validate()
        case .constant(let name):
            try FHIRPathPlanLimits.checkTokenBytes(name)
            guard allowedConstants.contains(name) else {
                throw FHIRPathEvaluationError.unknownConstant(name)
            }
        case .parenthesized(let inner), .unary(_, let inner):
            try inner.validate(allowedConstants: allowedConstants, inIteration: inIteration, budget: budget)
        case let .binary(_, lhs, rhs), let .indexer(lhs, rhs):
            try lhs.validate(allowedConstants: allowedConstants, inIteration: inIteration, budget: budget)
            try rhs.validate(allowedConstants: allowedConstants, inIteration: inIteration, budget: budget)
        case let .type(_, operand, typeName):
            try FHIRPathPlanLimits.checkTokenBytes(typeName)
            _ = try FHIRPathEvaluator.supportedTypeName(typeName)
            try operand.validate(allowedConstants: allowedConstants, inIteration: inIteration, budget: budget)
        case let .invocation(receiver, operation):
            try receiver?.validate(allowedConstants: allowedConstants, inIteration: inIteration, budget: budget)
            try validate(operation, allowedConstants: allowedConstants, inIteration: inIteration, budget: budget)
        case .typeArgument:
            throw FHIRPathEvaluationError.malformedExpression("type argument outside of ofType()")
        }
    }

    private func validate(
        _ operation: FHIRPathExpressionPlan.Invocation,
        allowedConstants: Set<String>,
        inIteration: Bool,
        budget: FHIRPathPlanBudget
    ) throws {
        switch operation {
        case .member(let name):
            try FHIRPathPlanLimits.checkTokenBytes(name)
        case .this:
            break
        case .index:
            guard inIteration else {
                throw FHIRPathEvaluationError.unsupported("$index outside of an iteration function")
            }
        case .total:
            throw FHIRPathEvaluationError.unsupported("$total (aggregate() is not supported)")
        case let .function(name, arguments, _):
            try FHIRPathPlanLimits.checkTokenBytes(name)
            let counts = try Self.parameterCounts(for: name)
            guard counts.contains(arguments.count) else {
                throw FHIRPathEvaluationError.malformedExpression("\(name)() expects \(counts) arguments, got \(arguments.count)")
            }
            if name == "ofType" {
                guard case .typeArgument(let typeName) = arguments[0] else {
                    throw FHIRPathEvaluationError.malformedExpression("ofType() requires a type argument")
                }
                try budget.enter()
                defer { budget.leave() }
                try FHIRPathPlanLimits.checkTokenBytes(typeName)
                _ = try FHIRPathEvaluator.supportedTypeName(typeName)
            } else {
                let iterates = ["where", "all", "exists", "select", "repeat"].contains(name)
                for argument in arguments {
                    try argument.validate(allowedConstants: allowedConstants, inIteration: inIteration || iterates, budget: budget)
                }
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRPathExpressionPlan.Literal {
    fileprivate func validate() throws {
        switch self {
        case .empty, .boolean:
            break
        case .string(let text):
            try FHIRPathPlanLimits.checkTokenBytes(text)
            try FHIRPathLiteralToken.validateString(text)
        case .number(let text):
            try FHIRPathPlanLimits.checkTokenBytes(text)
            _ = try FHIRPathLiteralToken.decimal(text)
        case let .quantity(number, unit):
            try FHIRPathPlanLimits.checkTokenBytes(number)
            try FHIRPathPlanLimits.checkTokenBytes(unit)
            _ = try FHIRPathLiteralToken.decimal(number)
            try FHIRPathLiteralToken.validateUnit(unit)
        case .temporal(let text):
            try FHIRPathPlanLimits.checkTokenBytes(text)
            try FHIRPathLiteralToken.validateTemporalShape(text)
            guard FHIRPathValue.parseTemporal(text) != nil else {
                throw FHIRPathEvaluationError.malformedExpression("invalid temporal token")
            }
        }
    }
}
