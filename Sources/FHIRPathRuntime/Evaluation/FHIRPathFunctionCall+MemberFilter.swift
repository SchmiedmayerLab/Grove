//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// The `where` criteria a form asks most: a member against a string, or several such comparisons on one member
/// joined by `or`, which is how SDC reaches an item (`descendants().where(linkId = 'x')`) or an answer
/// (`value.where(code = 'yes' or code = 'no')`).
///
/// Answered from the member itself rather than by evaluating the criteria on every element: over a whole
/// response that is thousands of evaluations per expression, and what they would find is the same.
@available(iOS 18, macOS 15, watchOS 11, *)
struct MemberFilter {
    let member: String
    let literals: Set<String>

    init?(criteria: FHIRPathExpressionPlan.Node) {
        guard let (member, literals) = Self.comparison(in: criteria) else {
            return nil
        }
        self.member = member
        self.literals = literals
    }

    private static func comparison(in node: FHIRPathExpressionPlan.Node) -> (String, Set<String>)? {
        switch node {
        case let .binary(.or, lhs, rhs):
            guard let left = comparison(in: lhs), let right = comparison(in: rhs), left.0 == right.0 else {
                return nil
            }
            return (left.0, left.1.union(right.1))
        case let .binary(.equal, lhs, rhs):
            guard case .invocation(nil, .member(let name)) = lhs, name.first?.isUppercase != true,
                  case .literal(.string(let text)) = rhs else {
                return nil
            }
            return (name, [FHIRPathExpressionPlan.unquote(text)])
        case .parenthesized(let inner):
            return comparison(in: inner)
        default:
            return nil
        }
    }

    /// The element's member, when it is a single string.
    static func string(_ member: String, of value: FHIRPathValue) -> String? {
        guard case .object(let node) = value else {
            return nil
        }
        let children = node.children(named: member)
        guard children.count == 1, case .string(let string) = children[0] else {
            return nil
        }
        return string
    }

    /// Whether an element has the member as a single string among the literals, which is when the criteria
    /// evaluate to `true` on it.
    func matches(_ value: FHIRPathValue) -> Bool {
        Self.string(member, of: value).map(literals.contains) ?? false
    }
}
