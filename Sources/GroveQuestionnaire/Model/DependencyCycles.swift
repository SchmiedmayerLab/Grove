//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Finds the nodes of a dependency graph that depend on themselves.
package enum DependencyCycles {
    private struct Frame<Node> {
        let node: Node
        let successors: [Node]
        var next = 0
    }

    /// The strongly connected components of more than one node, or of one node with an edge to itself.
    ///
    /// Tarjan's algorithm with an explicit stack: it visits every edge once, and a long chain does not overflow the stack.
    /// Neither the components nor their nodes have an order.
    package static func components<Node: Hashable>(of edges: [Node: Set<Node>]) -> [[Node]] {
        var indices: [Node: Int] = [:]
        var lowLinks: [Node: Int] = [:]
        var stack: [Node] = []
        var onStack: Set<Node> = []
        var cycles: [[Node]] = []
        for start in edges.keys where indices[start] == nil {
            var work: [Frame<Node>] = []
            func open(_ node: Node) {
                indices[node] = indices.count
                lowLinks[node] = indices[node]
                stack.append(node)
                onStack.insert(node)
                work.append(Frame(node: node, successors: Array(edges[node] ?? [])))
            }
            open(start)
            while !work.isEmpty {
                let frame = work[work.count - 1]
                let node = frame.node
                if frame.next < frame.successors.count {
                    work[work.count - 1].next += 1
                    let successor = frame.successors[frame.next]
                    if indices[successor] == nil {
                        open(successor)
                    } else if onStack.contains(successor) {
                        lowLinks[node] = min(lowLinks[node] ?? 0, indices[successor] ?? 0)
                    }
                    continue
                }
                work.removeLast()
                if let caller = work.last?.node {
                    lowLinks[caller] = min(lowLinks[caller] ?? 0, lowLinks[node] ?? 0)
                }
                guard lowLinks[node] == indices[node] else {
                    continue
                }
                var component: [Node] = []
                while let member = stack.popLast() {
                    onStack.remove(member)
                    component.append(member)
                    if member == node {
                        break
                    }
                }
                if component.count > 1 || edges[node]?.contains(node) == true {
                    cycles.append(component)
                }
            }
        }
        return cycles
    }
}
