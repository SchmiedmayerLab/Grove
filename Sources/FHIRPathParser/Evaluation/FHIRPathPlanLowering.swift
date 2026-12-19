//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Antlr4
import FHIRPathRuntime


/// Copies the parsed grammar into the evaluator's immutable input while the token sources are alive.
enum FHIRPathPlanLowering {
    typealias Node = FHIRPathExpressionPlan.Node

    static func lower(_ context: FHIRPathParser.ExpressionContext) throws -> Node {
        try FHIRPathParseLimits.checkTree(context)
        return try lower(context, budget: FHIRPathPlanBudget())
    }

    private static func lower(_ context: FHIRPathParser.ExpressionContext, budget: FHIRPathPlanBudget) throws -> Node {
        try budget.enter()
        defer { budget.leave() }
        switch context {
        case let context as FHIRPathParser.TermExpressionContext:
            return try lower(term: required(context.term()), budget: budget)
        case let context as FHIRPathParser.InvocationExpressionContext:
            return try .invocation(
                receiver: lower(required(context.expression()), budget: budget),
                operation: lower(invocation: required(context.invocation()), budget: budget)
            )
        case let context as FHIRPathParser.IndexerExpressionContext:
            return try .indexer(
                receiver: lower(required(context.expression(0)), budget: budget),
                index: lower(required(context.expression(1)), budget: budget)
            )
        case let context as FHIRPathParser.PolarityExpressionContext:
            let operation = try required(FHIRPathExpressionPlan.UnaryOperator(rawValue: required(context.operatorText)))
            return try .unary(operation: operation, operand: lower(required(context.expression()), budget: budget))
        case let context as FHIRPathParser.TypeExpressionContext:
            let operation = try required(FHIRPathExpressionPlan.TypeOperator(rawValue: required(context.operatorText)))
            return try .type(
                operation: operation,
                operand: lower(required(context.expression()), budget: budget),
                name: required(context.typeSpecifier()).getText()
            )
        case is FHIRPathParser.AdditiveExpressionContext,
             is FHIRPathParser.MultiplicativeExpressionContext,
             is FHIRPathParser.UnionExpressionContext,
             is FHIRPathParser.InequalityExpressionContext,
             is FHIRPathParser.EqualityExpressionContext,
             is FHIRPathParser.MembershipExpressionContext,
             is FHIRPathParser.AndExpressionContext,
             is FHIRPathParser.OrExpressionContext,
             is FHIRPathParser.ImpliesExpressionContext:
            let operation = try required(FHIRPathExpressionPlan.BinaryOperator(rawValue: required(context.operatorText)))
            let operands = context.getRuleContexts(FHIRPathParser.ExpressionContext.self)
            guard operands.count == 2 else {
                throw FHIRPathEvaluationError.malformedExpression("binary operation without two operands")
            }
            return try .binary(operation: operation, lhs: lower(operands[0], budget: budget), rhs: lower(operands[1], budget: budget))
        default:
            throw FHIRPathEvaluationError.unsupported("expression form '\(context.getText())'")
        }
    }

    private static func lower(term: FHIRPathParser.TermContext, budget: FHIRPathPlanBudget) throws -> Node {
        switch term {
        case let term as FHIRPathParser.LiteralTermContext:
            return try .literal(lower(literal: required(term.literal())))
        case let term as FHIRPathParser.InvocationTermContext:
            return try .invocation(receiver: nil, operation: lower(invocation: required(term.invocation()), budget: budget))
        case let term as FHIRPathParser.ExternalConstantTermContext:
            let constant = try required(term.externalConstant())
            let name = try required(constant.identifier()?.getText() ?? constant.STRING()?.getText())
            return .constant(FHIRPathExpressionPlan.unquote(name))
        case let term as FHIRPathParser.ParenthesizedTermContext:
            return try .parenthesized(lower(required(term.expression()), budget: budget))
        default:
            throw FHIRPathEvaluationError.unsupported("term '\(term.getText())'")
        }
    }

    private static func lower(invocation: FHIRPathParser.InvocationContext, budget: FHIRPathPlanBudget) throws -> FHIRPathExpressionPlan.Invocation {
        switch invocation {
        case let invocation as FHIRPathParser.MemberInvocationContext:
            return try .member(FHIRPathExpressionPlan.unquote(required(invocation.identifier()).getText()))
        case let invocation as FHIRPathParser.FunctionInvocationContext:
            let function = try required(invocation.function())
            let spelling = try required(function.identifier()).getText()
            let name = FHIRPathExpressionPlan.unquote(spelling)
            let arguments = function.paramList()?.expression() ?? []
            // Preserve the existing type-spelling semantics, including when the input is empty.
            let lowered = try arguments.map { argument -> Node in
                if name == "ofType" {
                    try budget.enter()
                    defer { budget.leave() }
                    return .typeArgument(argument.getText())
                }
                return try lower(argument, budget: budget)
            }
            return .function(name: name, arguments: lowered, bareIdentifier: spelling == name)
        case is FHIRPathParser.ThisInvocationContext:
            return .this
        case is FHIRPathParser.IndexInvocationContext:
            return .index
        case is FHIRPathParser.TotalInvocationContext:
            return .total
        default:
            throw FHIRPathEvaluationError.unsupported("invocation '\(invocation.getText())'")
        }
    }

    private static func lower(literal: FHIRPathParser.LiteralContext) throws -> FHIRPathExpressionPlan.Literal {
        switch literal {
        case is FHIRPathParser.NullLiteralContext:
            return .empty
        case is FHIRPathParser.BooleanLiteralContext:
            return .boolean(literal.getText() == "true")
        case is FHIRPathParser.StringLiteralContext:
            return .string(literal.getText())
        case is FHIRPathParser.NumberLiteralContext:
            return .number(literal.getText())
        case is FHIRPathParser.DateTimeLiteralContext, is FHIRPathParser.TimeLiteralContext:
            return .temporal(literal.getText())
        case let literal as FHIRPathParser.QuantityLiteralContext:
            let quantity = try required(literal.quantity())
            return try .quantity(number: required(quantity.NUMBER()).getText(), unit: quantity.unit()?.getText() ?? "1")
        default:
            throw FHIRPathEvaluationError.unsupported("literal '\(literal.getText())'")
        }
    }

    private static func required<Value>(_ value: Value?) throws -> Value {
        guard let value else {
            throw FHIRPathEvaluationError.malformedExpression("missing parser subtree or token")
        }
        return value
    }
}


extension ParserRuleContext {
    fileprivate var operatorText: String? {
        children?.compactMap { ($0 as? TerminalNode)?.getText() }.first
    }
}
