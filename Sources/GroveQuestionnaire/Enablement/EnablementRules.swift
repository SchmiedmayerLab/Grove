//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// The items of a form with the conditions that decide which of them are enabled.
///
/// FHIR JSON translates its items into these rules for pair validation and the public enablement API. Items are named by
/// their position in document order.
package struct EnablementRules: Sendable {
    /// A part of an item's condition. An operand is the position of another node of the same item, which precedes this one.
    package enum Node: Sendable {
        /// A condition that cannot be evaluated.
        case unknown
        /// Compares the answers of the item `question`.
        case comparison(question: Int, EnablementOperator, EnablementValue)
        /// The item's expression.
        case expression
        /// A test the caller of the evaluation makes, named by `key`: of the answers of the item `question`, or of the
        /// occurrence itself without one.
        case test(question: Int?, key: Int)
        case all([Int])
        case any([Int])
    }

    package enum Kind: Sendable {
        case group
        case display
        case question
    }

    package struct Item: Sendable {
        package let kind: Kind
        package let parent: Int?
        /// The items directly beneath this one, in document order.
        package fileprivate(set) var children: [Int] = []
        /// The nodes of the item's condition. The last one decides; an item without nodes has no condition.
        package let nodes: [Node]
        /// How many of the first nodes are conditions of their own, whose results an evaluation can report.
        package let conditionCount: Int
        /// Whether the item's enablement depends on itself, through conditions or enclosing items.
        package fileprivate(set) var isCyclic = false

        package init(kind: Kind, parent: Int?, nodes: [Node], conditionCount: Int = 0) {
            self.kind = kind
            self.parent = parent
            self.nodes = nodes
            self.conditionCount = conditionCount
        }
    }

    package private(set) var items: [Item]
    /// The items without an enclosing item.
    package let roots: [Int]
    /// The items of each dependency cycle, in document order. A condition that cannot be evaluated closes no cycle.
    package let cycles: [[Int]]

    package init(items: [Item]) {
        var items = items
        var dependencies: [Int: Set<Int>] = [:]
        for (index, item) in items.enumerated() {
            var needed: Set<Int> = []
            for node in item.nodes {
                switch node {
                case .comparison(let question, _, _), .test(let question?, _):
                    needed.insert(question)
                case .unknown, .expression, .test, .all, .any:
                    break
                }
            }
            if let parent = item.parent {
                items[parent].children.append(index)
                needed.insert(parent)
            }
            dependencies[index] = needed
        }
        roots = items.indices.filter { items[$0].parent == nil }
        cycles = DependencyCycles.components(of: dependencies).map { $0.sorted() }.sorted { $0[0] < $1[0] }
        for member in cycles.joined() {
            items[member].isCyclic = true
        }
        self.items = items
    }
}
