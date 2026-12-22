//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

extension RequiredBindingProfileEvidence {
    package struct Occurrence: Sendable, Equatable {
        /// Zero-based field occurrence, or the immediate original parent array index for a nested binding.
        package let index: Int
        /// Original enclosing array indices, ordered from the root, excluding the immediate index.
        package let parentIndices: [Int]
        package let membership: Membership
        /// A required CodeableConcept binding needs at least one member Coding per occurrence.
        package let matchingCodingIndices: [Int]
        package let unresolvedCodingIndices: [Int]

        init(
            index: Int, membership: Membership, matchingCodingIndices: [Int], unresolvedCodingIndices: [Int], parentIndices: [Int] = []
        ) {
            self.index = index
            self.parentIndices = parentIndices
            self.membership = membership
            self.matchingCodingIndices = matchingCodingIndices
            self.unresolvedCodingIndices = unresolvedCodingIndices
        }
    }
}

extension RequiredBindingEvaluator {
    // Recursive parents can exceed the wearable traversal's fixed-depth occurrence path.
    typealias NestedPrimitiveParent = (members: Object, indices: [Int])

    enum PlanActionCode: Sendable, Equatable {
        case action
        case condition
        case relatedAction
        case participant

        var nestedParent: String? {
            switch self {
            case .action: nil
            case .condition: "condition"
            case .relatedAction: "relatedAction"
            case .participant: "participant"
            }
        }

        var requiresValue: Bool { self != .action }
    }
}

extension RequiredBindingEvaluator.Field {
    private static let maximumActionDepth = 32

    private static func children(
        named name: String,
        in parent: RequiredBindingEvaluator.NestedPrimitiveParent,
        remaining: inout Int,
        checkCancellation: () throws -> Void
    ) throws -> (parents: [RequiredBindingEvaluator.NestedPrimitiveParent], unresolved: Bool) {
        try checkCancellation()
        let member = StructuralRuleEvaluator.Member(name: name, repeating: true, wireKind: .object)
        guard case .known(let values) = member.occurrences(in: parent.members, remaining: &remaining) else {
            return ([], true)
        }
        var parents: [RequiredBindingEvaluator.NestedPrimitiveParent] = []
        var unresolved = false
        for (index, value) in values.enumerated() {
            try checkCancellation()
            guard member.wireKind.matches(value), let object = value.object,
                  object["extension"] == nil, object["_extension"] == nil,
                  object["modifierExtension"] == nil, object["_modifierExtension"] == nil else {
                unresolved = true
                continue
            }
            parents.append((members: object, indices: parent.indices + [index]))
        }
        return (parents, unresolved)
    }

    /// Shared singleton primitive read at an exactly reached physical parent occurrence.
    func inspectNestedPrimitiveCode(
        in parent: RequiredBindingEvaluator.NestedPrimitiveParent,
        required: Bool,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        record: (RequiredBindingEvaluator.Occurrence) -> Void
    ) -> Bool {
        let leaf = StructuralRuleEvaluator.Member(name: name, repeating: false, wireKind: .string)
        guard let index = parent.indices.last,
              case .known(let selected) = leaf.occurrences(in: parent.members, remaining: &remaining) else {
            return true
        }
        guard let code = selected.first else {
            return required
        }
        let membership = table.primitive(code)
        record(.init(
            index: index,
            membership: membership,
            matchingCodingIndices: [],
            unresolvedCodingIndices: [],
            parentIndices: Array(parent.indices.dropLast())
        ))
        return membership == .unresolved
    }

    func nestedPrimitiveCodeEvidence(
        in root: RequiredBindingEvaluator.Object, table: RequiredBindingEvaluator.Table, remaining: inout Int
    ) -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        if let planActionCode {
            return planActionCodeEvidence(in: root, plan: planActionCode, table: table, remaining: &remaining)
        }
        return documentRelationshipEvidence(in: root, table: table, remaining: &remaining)
    }

    func planActionCodeEvidence(
        in root: RequiredBindingEvaluator.Object,
        plan: RequiredBindingEvaluator.PlanActionCode,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int
    ) -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        var values: [RequiredBindingEvaluator.Occurrence] = []
        do {
            let unresolved = try inspectPlanActionCodes(in: root, plan: plan, table: table, remaining: &remaining) { values.append($0) }
            try Task.checkCancellation()
            return (values, unresolved)
        } catch {
            // The legacy detailed API is nonthrowing. A cancelled traversal supplies no evidence.
            return ([], true)
        }
    }

    func planActionFailureLocation(
        _ occurrence: RequiredBindingEvaluator.Occurrence, plan: RequiredBindingEvaluator.PlanActionCode
    ) -> String {
        let actionIndices = plan.nestedParent == nil ? occurrence.parentIndices + [occurrence.index] : occurrence.parentIndices
        let path = "PlanDefinition" + actionIndices.map { ".action[\($0)]" }.joined()
        if let nestedParent = plan.nestedParent {
            return path + ".\(nestedParent)[\(occurrence.index)]." + name
        }
        return path + "." + name
    }

    /// Follow only the proven R4 action.action content-reference edge, in original array order.
    func inspectPlanActionCodes(
        in root: RequiredBindingEvaluator.Object,
        plan: RequiredBindingEvaluator.PlanActionCode,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        checkCancellation: () throws -> Void = { try Task.checkCancellation() },
        record: (RequiredBindingEvaluator.Occurrence) -> Void
    ) throws -> Bool {
        try checkCancellation()
        let rootChildren = try Self.children(
            named: "action", in: (members: root, indices: []), remaining: &remaining, checkCancellation: checkCancellation
        )
        var values: [RequiredBindingEvaluator.Occurrence] = []
        var pending = Array(rootChildren.parents.reversed())
        var unresolved = rootChildren.unresolved
        while let action = pending.popLast() {
            try checkCancellation()
            if let nestedParent = plan.nestedParent {
                let children = try Self.children(named: nestedParent, in: action, remaining: &remaining, checkCancellation: checkCancellation)
                unresolved = unresolved || children.unresolved
                for parent in children.parents {
                    try checkCancellation()
                    unresolved = inspectNestedPrimitiveCode(
                        in: parent, required: plan.requiresValue, table: table, remaining: &remaining
                    ) { values.append($0) } || unresolved
                }
            } else {
                unresolved = inspectNestedPrimitiveCode(
                    in: action, required: plan.requiresValue, table: table, remaining: &remaining
                ) { values.append($0) } || unresolved
            }
            if action.indices.count == Self.maximumActionDepth {
                unresolved = unresolved || action.members["action"] != nil || action.members["_action"] != nil
                continue
            }
            let children = try Self.children(named: "action", in: action, remaining: &remaining, checkCancellation: checkCancellation)
            unresolved = unresolved || children.unresolved
            pending.append(contentsOf: children.parents.reversed())
        }
        try checkCancellation()
        // Publish occurrences only after a complete, uncancelled traversal.
        values.forEach(record)
        return unresolved
    }
}
