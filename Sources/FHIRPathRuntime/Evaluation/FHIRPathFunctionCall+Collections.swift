//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// Limits repeat work and subsequent collection/string expansion to one million
/// units in a top-level evaluation. A first repeat activates the shared budget
/// for all evaluator copies. Other expression evaluation and the complexity of
/// structural equality retain their existing limits.
final class FHIRPathRepeatBudget {
    // Full Unicode case mappings emit at most three scalars of four UTF-8 bytes each.
    static let caseMappingExpansion = 12

    private(set) var isActive = false
    private var remaining = 1_000_000

    func activate() {
        isActive = true
    }

    func charge(_ units: Int = 1) throws {
        guard units >= 0, units <= remaining else {
            throw FHIRPathEvaluationError.unsupported("repeat() work limit exceeded")
        }
        remaining -= units
    }

    func chargeProduct(_ count: Int, _ size: Int) throws {
        let product = count.multipliedReportingOverflow(by: size)
        guard !product.overflow else {
            throw FHIRPathEvaluationError.unsupported("repeat() work limit exceeded")
        }
        try charge(product.partialValue)
    }

    /// Charge an upper bound on the replacement bytes before Foundation allocates the result.
    /// Match non-overlapping ranges with the same default Foundation search options.
    func chargeReplacement(_ value: String, pattern: String, substitution: String) throws {
        try charge(value.utf8.count)
        try charge(pattern.utf8.count)
        let bytes = substitution.utf8.count
        if pattern.isEmpty {
            try chargeProduct(value.utf16.count, bytes)
            try charge(bytes)
            return
        }
        let source = value as NSString
        var offset = 0
        while offset < source.length {
            let range = source.range(of: pattern, options: [], range: NSRange(location: offset, length: source.length - offset))
            guard range.location != NSNotFound else {
                break
            }
            guard range.length > 0 else {
                throw FHIRPathEvaluationError.unsupported("repeat() work limit exceeded")
            }
            try charge()
            try charge(bytes)
            offset = NSMaxRange(range)
        }
    }

    func chargeValues(_ values: [FHIRPathValue]) throws {
        try charge(values.count)
        for value in values {
            try chargeString(value)
        }
    }

    func chargeString(_ value: FHIRPathValue) throws {
        if case .string(let string) = value {
            try charge(string.utf8.count)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRPathFunctionCall {
    // MARK: Existence

    func evaluateExistence() throws -> [FHIRPathValue] {
        switch name {
        case "empty":
            try requireParams(0...0)
            return [.boolean(input.isEmpty)]
        case "exists":
            try requireParams(0...1)
            if params.isEmpty {
                return [.boolean(!input.isEmpty)]
            }
            let matches = try iterate(0) { criteria, item in
                try FHIRPathEvaluator.singletonBoolean(of: criteria) == .true ? [item] : []
            }
            return [.boolean(!matches.isEmpty)]
        case "all":
            try requireParams(1...1)
            let failures = try iterate(0) { criteria, item in
                try FHIRPathEvaluator.singletonBoolean(of: criteria) == .true ? [] : [item]
            }
            return [.boolean(failures.isEmpty)]
        case "allTrue":
            return [.boolean(input.allSatisfy { $0 == .boolean(true) })]
        case "anyTrue":
            return [.boolean(input.contains(.boolean(true)))]
        case "allFalse":
            return [.boolean(input.allSatisfy { $0 == .boolean(false) })]
        case "anyFalse":
            return [.boolean(input.contains(.boolean(false)))]
        default:
            return try evaluateCardinality()
        }
    }

    // MARK: Cardinality

    private func evaluateCardinality() throws -> [FHIRPathValue] {
        switch name {
        case "count":
            try requireParams(0...0)
            return [.integer(input.count)]
        case "distinct":
            return try evaluator.union([], input)
        case "isDistinct":
            var seen: [FHIRPathValue] = []
            for value in input {
                try evaluator.activeRepeatBudget?.charge()
                if try evaluator.collectionContains(seen, matching: { $0 == value }) {
                    return [.boolean(false)]
                }
                try evaluator.activeRepeatBudget?.chargeString(value)
                seen.append(value)
            }
            return [.boolean(true)]
        case "hasValue":
            return [.boolean(input.count == 1 && { if case .object = input[0] { false } else { true } }())]
        default:
            return try evaluateProjection()
        }
    }

    // MARK: Filtering & Projection

    private func evaluateProjection() throws -> [FHIRPathValue] {
        switch name {
        case "where":
            try requireParams(1...1)
            if let filter = MemberFilter(criteria: params[0]) {
                return input.filter(filter.matches)
            }
            return try iterate(0) { criteria, item in
                try FHIRPathEvaluator.singletonBoolean(of: criteria) == .true ? [item] : []
            }
        case "select":
            try requireParams(1...1)
            return try iterate(0) { value, _ in value }
        case "extension":
            try requireParams(1...1)
            guard case .string(let url)? = try param(0).singleton else {
                return []
            }
            return input.flatMap { value -> [FHIRPathValue] in
                guard case .object(let node) = value else {
                    return []
                }
                return node.children(named: "extension")
                    .filter { $0.stringMember("url") == url }
                    .map(FHIRPathValue.init(node:))
            }
        case "ofType":
            try requireParams(1...1)
            guard case .typeArgument(let typeName) = params[0] else {
                throw FHIRPathEvaluationError.malformedExpression("ofType() requires a type argument")
            }
            return try input.filter { try FHIRPathEvaluator.matchesType($0, name: typeName) }
        default:
            return try evaluateSubsetting()
        }
    }

    // MARK: Subsetting

    private func evaluateSubsetting() throws -> [FHIRPathValue] {
        switch name {
        case "first":
            return input.first.map { [$0] } ?? []
        case "last":
            return input.last.map { [$0] } ?? []
        case "tail":
            return Array(input.dropFirst())
        case "skip":
            try requireParams(1...1)
            guard case .integer(let count)? = try param(0).singleton else {
                return []
            }
            return Array(input.dropFirst(Swift.max(0, count)))
        case "take":
            try requireParams(1...1)
            guard case .integer(let count)? = try param(0).singleton else {
                return []
            }
            return Array(input.prefix(Swift.max(0, count)))
        case "single":
            guard input.count <= 1 else {
                throw FHIRPathEvaluationError.typeMismatch("single() on a collection with \(input.count) items")
            }
            return input
        default:
            return try evaluateTraversal()
        }
    }

    // MARK: Traversal & Combining

    private func evaluateTraversal() throws -> [FHIRPathValue] {
        switch name {
        case "children":
            return input.flatMap { value -> [FHIRPathValue] in
                guard case .object(let node) = value else {
                    return []
                }
                return node.allChildren.map(FHIRPathValue.init(node:))
            }
        case "repeat":
            try requireParams(1...1)
            return try evaluateRepeat()
        case "descendants":
            return input.flatMap { value -> [FHIRPathValue] in
                guard case .object(let node) = value else {
                    return []
                }
                return node.allDescendants.map(FHIRPathValue.init(node:))
            }
        case "intersect":
            try requireParams(1...1)
            return try intersect(param(0))
        case "combine":
            try requireParams(1...1)
            let other = try param(0)
            try evaluator.activeRepeatBudget?.chargeValues(input)
            try evaluator.activeRepeatBudget?.chargeValues(other)
            return input + other
        case "union":
            try requireParams(1...1)
            return try evaluator.union(input, param(0))
        default:
            return try evaluateConversion()
        }
    }

    private func intersect(_ other: [FHIRPathValue]) throws -> [FHIRPathValue] {
        guard !input.isEmpty, !other.isEmpty else {
            return []
        }
        let budget = evaluator.activeRepeatBudget
        try budget?.chargeValues(input)
        try budget?.chargeValues(other)
        var result: [FHIRPathValue] = []
        for candidate in input {
            let matches = { (value: FHIRPathValue) in candidate.fhirEquals(value) == .true }
            if try evaluator.collectionContains(other, matching: matches),
               try !evaluator.collectionContains(result, matching: matches) {
                result.append(candidate)
            }
        }
        return result
    }

    /// Projects each frontier item, expanding only newly discovered results. Input items
    /// are not part of the result unless a projection produces them.
    private func evaluateRepeat() throws -> [FHIRPathValue] {
        let budget = evaluator.repeatBudget
        budget.activate()
        var itemEvaluator = evaluator
        var frontier = input
        var result: [FHIRPathValue] = []
        while !frontier.isEmpty {
            var next: [FHIRPathValue] = []
            for (index, item) in frontier.enumerated() {
                try budget.charge()
                try budget.chargeString(item)
                itemEvaluator.iterationIndex = index
                let projected = try itemEvaluator.evaluate(params[0], focus: [item])
                try budget.charge(projected.count)
                for candidate in projected {
                    try budget.chargeString(candidate)
                    let seen = try result.contains { known in
                        try budget.charge()
                        return known.fhirEquals(candidate) == .true
                    }
                    if !seen {
                        result.append(candidate)
                        next.append(candidate)
                    }
                }
            }
            frontier = next
        }
        return result
    }
}
