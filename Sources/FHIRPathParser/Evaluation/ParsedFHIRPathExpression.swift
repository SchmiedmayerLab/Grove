//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Antlr4
import Foundation


private final class SyntaxErrorCollector: BaseErrorListener {
    private(set) var firstMessage: String?

    override func syntaxError<T>(
        _ recognizer: Recognizer<T>,
        _ offendingSymbol: AnyObject?,
        _ line: Int,
        _ charPositionInLine: Int,
        _ msg: String,
        _ exception: AnyObject?
    ) {
        if firstMessage == nil {
            firstMessage = "line \(line):\(charPositionInLine) \(msg)"
        }
    }
}


/// Serializes all ANTLR parsing: the generated parser's shared ATN/DFA caches are
/// mutated during parsing and are not thread-safe, so concurrent parses crash.
private let fhirPathParsingLock = NSLock()


/// A parsed FHIRPath expression, ready for repeated evaluation.
///
/// Retains the lexer and token stream alongside the parse tree: ANTLR tokens hold
/// only weak references to their source stream and read their text lazily, so a
/// bare tree would lose its token text once the parsing locals deallocate.
public final class ParsedFHIRPathExpression: @unchecked Sendable {
    // Only read once parsed: ANTLR looks token text up on each ask and caches nothing on the tree.
    let tree: FHIRPathParser.ExpressionContext
    /// Portable expression input for the shared evaluator and generated plans.
    public let plan: FHIRPathExpressionPlan
    // periphery:ignore - strong lifetime anchor for ANTLR's weakly referenced token sources
    private let retainedSources: [AnyObject]

    fileprivate init(tree: FHIRPathParser.ExpressionContext, plan: FHIRPathExpressionPlan, retainedSources: [AnyObject]) {
        self.tree = tree
        self.plan = plan
        self.retainedSources = retainedSources
    }

    /// Evaluates the expression against the given context.
    @available(iOS 18, macOS 15, watchOS 11, *)
    public func evaluate(context: FHIRPathEvaluationContext) throws -> [FHIRPathValue] {
        try plan.evaluate(context: context)
    }

    /// Evaluates the expression and applies FHIRPath singleton boolean conversion:
    /// ``FHIRPathBoolean/empty`` for empty, the value for a boolean singleton,
    /// ``FHIRPathBoolean/true`` for any other singleton.
    @available(iOS 18, macOS 15, watchOS 11, *)
    public func evaluateBoolean(context: FHIRPathEvaluationContext) throws -> FHIRPathBoolean {
        try FHIRPathEvaluator.singletonBoolean(of: evaluate(context: context))
    }
}


extension FHIRPathExpression {
    /// Parses a FHIRPath expression, throwing on syntax errors.
    public static func parse(_ expression: String) throws -> ParsedFHIRPathExpression {
        try Task.checkCancellation()
        guard expression.utf8.prefix(FHIRPathPlanLimits.sourceBytes + 1).count <= FHIRPathPlanLimits.sourceBytes else {
            throw FHIRPathPlanLimits.exceeded("source byte")
        }
        fhirPathParsingLock.lock()
        defer {
            fhirPathParsingLock.unlock()
        }
        try Task.checkCancellation()
        let stream = ANTLRInputStream(expression)
        let lexer = FHIRPathLexer(stream)
        let errors = SyntaxErrorCollector()
        lexer.removeErrorListeners()
        lexer.addErrorListener(errors)
        // Lex completely under the token and recursion limits before entering the grammar.
        let tokens = try FHIRPathParseLimits.tokenize(lexer)
        if let message = errors.firstMessage {
            throw FHIRPathEvaluationError.syntaxError(message)
        }
        try Task.checkCancellation()
        let tokenSource = ListTokenSource(tokens)
        let tokenStream = CommonTokenStream(tokenSource)
        let parser = try FHIRPathParser(tokenStream)
        parser.removeErrorListeners()
        parser.addErrorListener(errors)
        parser.setErrorHandler(BailErrorStrategy())
        let tree: FHIRPathParser.ExpressionContext
        do {
            tree = try parser.expression()
        } catch ANTLRException.parseCancellation {
            throw FHIRPathEvaluationError.syntaxError(errors.firstMessage ?? "invalid expression")
        }
        try Task.checkCancellation()
        if let message = errors.firstMessage {
            throw FHIRPathEvaluationError.syntaxError(message)
        }
        guard try tokenStream.LA(1) == FHIRPathParser.Tokens.EOF.rawValue else {
            throw FHIRPathEvaluationError.syntaxError("unexpected token after expression")
        }
        let plan = try FHIRPathExpressionPlan(root: FHIRPathPlanLowering.lower(tree))
        try Task.checkCancellation()
        return ParsedFHIRPathExpression(tree: tree, plan: plan, retainedSources: [stream, lexer, tokenSource, tokenStream, parser])
    }

    /// Evaluates a FHIRPath expression against the given context.
    ///
    /// The supported surface is the subset required by SDC questionnaires
    /// (paths, comparisons, arithmetic, boolean logic, and the common collection,
    /// string, math, and aggregate functions, plus SDC's `weight()`); anything
    /// outside it throws rather than mis-evaluating.
    @available(iOS 18, macOS 15, watchOS 11, *)
    public static func evaluate(expression: String, context: FHIRPathEvaluationContext) throws -> [FHIRPathValue] {
        try parse(expression).evaluate(context: context)
    }

    /// Evaluates an expression and applies FHIRPath singleton boolean conversion:
    /// ``FHIRPathBoolean/empty`` for empty, the value for a boolean singleton,
    /// ``FHIRPathBoolean/true`` for any other singleton.
    @available(iOS 18, macOS 15, watchOS 11, *)
    public static func evaluateBoolean(expression: String, context: FHIRPathEvaluationContext) throws -> FHIRPathBoolean {
        try parse(expression).evaluateBoolean(context: context)
    }
}
