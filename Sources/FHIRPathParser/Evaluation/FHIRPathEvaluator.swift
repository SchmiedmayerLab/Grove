//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@available(iOS 18, macOS 15, watchOS 11, *)
struct FHIRPathEvaluator {
    typealias Node = FHIRPathExpressionPlan.Node
    typealias Invocation = FHIRPathExpressionPlan.Invocation

    let context: FHIRPathEvaluationContext
    /// The `$index` within the innermost iteration function, if any.
    var iterationIndex: Int?
    /// Shared by every evaluator copy in one top-level evaluation.
    let repeatBudget = FHIRPathRepeatBudget()

    var activeRepeatBudget: FHIRPathRepeatBudget? {
        repeatBudget.isActive ? repeatBudget : nil
    }

    func evaluate(_ node: Node, focus: [FHIRPathValue]) throws -> [FHIRPathValue] {
        switch node {
        case .literal(let literal):
            return try evaluate(literal: literal)
        case .constant(let name):
            guard let values = context.constants[name] else {
                throw FHIRPathEvaluationError.unknownConstant(name)
            }
            return values
        case .parenthesized(let inner):
            return try evaluate(inner, focus: focus)
        case let .invocation(receiver, invocation):
            return try evaluateInvocation(receiver, invocation, focus: focus)
        case let .indexer(receiver, index):
            return try evaluateIndexer(receiver, index: index, focus: focus)
        case let .unary(operation, operand):
            return try evaluatePolarity(operation, operand: operand, focus: focus)
        case let .binary(operation, lhs, rhs):
            return try evaluateBinary(operation, lhs: lhs, rhs: rhs, focus: focus)
        case let .type(operation, operand, name):
            return try evaluateType(operation, operand: operand, name: name, focus: focus)
        case .typeArgument:
            throw FHIRPathEvaluationError.malformedExpression("type argument outside of ofType()")
        }
    }

    private func evaluateIndexer(_ receiver: Node, index: Node, focus: [FHIRPathValue]) throws -> [FHIRPathValue] {
        let input = try evaluate(receiver, focus: focus)
        guard case .integer(let offset)? = try evaluate(index, focus: focus).singleton else {
            return []
        }
        return input.indices.contains(offset) ? [input[offset]] : []
    }

    private func evaluateInvocation(_ receiver: Node?, _ invocation: Invocation, focus: [FHIRPathValue]) throws -> [FHIRPathValue] {
        guard let receiver else {
            return try evaluate(invocation: invocation, input: focus, focus: focus, isRootTerm: true)
        }
        if let cache = context.descendants {
            if let constant = cachedDescendants(receiver, invocation, in: cache) {
                return try cache.descendants(of: constant) { try self.evaluateUncached(receiver, invocation, focus: focus) }
            }
            if case let .function(name, arguments, true) = invocation, name == "where", arguments.count == 1,
               let filter = MemberFilter(criteria: arguments[0]), case let .invocation(innerReceiver?, innerInvocation) = receiver,
               let constant = cachedDescendants(innerReceiver, innerInvocation, in: cache) {
                return try cache.descendants(of: constant, whose: filter.member, isAmong: filter.literals) {
                    try self.evaluateUncached(innerReceiver, innerInvocation, focus: focus)
                }
            }
        }
        return try evaluateUncached(receiver, invocation, focus: focus)
    }

    private func evaluateUncached(_ receiver: Node, _ invocation: Invocation, focus: [FHIRPathValue]) throws -> [FHIRPathValue] {
        try evaluate(invocation: invocation, input: evaluate(receiver, focus: focus), focus: focus)
    }

    /// The constant whose kept descendants this invocation reads, when that is what it does.
    private func cachedDescendants(_ receiver: Node, _ invocation: Invocation, in cache: FHIRPathDescendantsCache) -> String? {
        guard case .constant(let name) = receiver, cache.keeps(name),
              case let .function(function, arguments, true) = invocation, function == "descendants", arguments.isEmpty else {
            return nil
        }
        return name
    }

    // MARK: Invocations

    private func evaluate(
        invocation: Invocation,
        input: [FHIRPathValue],
        focus: [FHIRPathValue],
        isRootTerm: Bool = false
    ) throws -> [FHIRPathValue] {
        switch invocation {
        case .member(let name):
            return evaluate(member: name, input: input, isRootTerm: isRootTerm)
        case let .function(name, arguments, _):
            return try FHIRPathFunctionCall(evaluator: self, name: name, params: arguments, input: input, focus: focus).evaluate()
        case .this:
            return focus
        case .index:
            guard let iterationIndex else {
                throw FHIRPathEvaluationError.unsupported("$index outside of an iteration function")
            }
            return [.integer(iterationIndex)]
        case .total:
            throw FHIRPathEvaluationError.unsupported("$total (aggregate() is not supported)")
        }
    }

    private func evaluate(member name: String, input: [FHIRPathValue], isRootTerm: Bool) -> [FHIRPathValue] {
        // A leading type name (e.g. `QuestionnaireResponse.item`) filters by resourceType.
        if isRootTerm, name.first?.isUppercase == true {
            let matching = input.filter {
                if case .object(let node) = $0 { node.stringMember("resourceType") == name } else { false }
            }
            let anyResource = input.contains {
                if case .object(let node) = $0 { node.stringMember("resourceType") != nil } else { false }
            }
            if !matching.isEmpty || anyResource {
                return matching
            }
        }
        return input.flatMap { value -> [FHIRPathValue] in
            guard case .object(let node) = value else {
                return []
            }
            return node.children(named: name).map(FHIRPathValue.init(node:))
        }
    }
}
