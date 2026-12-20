//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

extension RequiredBindingEvaluator.Field {
    var diagnosticPath: String {
        if let nestedPrimitive {
            return nestedPrimitive.path + "." + name
        }
        if let planActionCode {
            return ["action", planActionCode.nestedParent, name].compactMap { $0 }.joined(separator: ".")
        }
        if documentRelationship {
            return "relatesTo.code"
        }
        if let identifierSlice {
            return "identifier:\(identifierSlice.name).use"
        }
        if let componentSlice {
            return "component:\(componentSlice.name).\(name)"
        }
        if identifierAggregate {
            return "identifier.use"
        }
        if quantityComparatorChoice != nil {
            return "valueQuantity.comparator"
        }
        if providerExtension != nil {
            return "extension:provider.valueCode"
        }
        return componentDataAbsentReason ? "component.dataAbsentReason" : name
    }

    func documentRelationshipEvidence(
        in root: RequiredBindingEvaluator.Object, table: RequiredBindingEvaluator.Table, remaining: inout Int
    ) -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        var values: [RequiredBindingEvaluator.Occurrence] = []
        let unresolved = inspectDocumentRelationships(in: root, table: table, remaining: &remaining) { values.append($0) }
        return (values, unresolved)
    }

    /// The compact and detailed callers share the physical relatesTo occurrence traversal.
    func inspectDocumentRelationships(
        in root: RequiredBindingEvaluator.Object,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        record: (RequiredBindingEvaluator.Occurrence) -> Void
    ) -> Bool {
        let parent = StructuralRuleEvaluator.Member(name: "relatesTo", repeating: true, wireKind: .object)
        guard case .known(let occurrences) = parent.occurrences(in: root, remaining: &remaining) else {
            return true
        }
        var unresolved = false
        for (index, value) in occurrences.enumerated() {
            guard parent.wireKind.matches(value), let object = value.object,
                  object.keys.allSatisfy({ $0 == "id" || $0 == "code" || $0 == "target" }),
                  object["id"] == nil || object["id"]?.string?.isEmpty == false else {
                unresolved = true
                continue
            }
            let occurrence: RequiredBindingEvaluator.NestedPrimitiveParent = (members: object, indices: [index])
            unresolved = inspectNestedPrimitiveCode(in: occurrence, required: true, table: table, remaining: &remaining, record: record) || unresolved
        }
        return unresolved
    }
}
