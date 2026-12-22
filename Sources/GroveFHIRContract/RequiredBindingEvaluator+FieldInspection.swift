//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

extension RequiredBindingEvaluator {
    struct InspectionMode {
        let detailed: Bool
        let optionalRoot: Bool
        let optionalLeaf: Bool

        init(detailed: Bool, optionalRoot: Bool = false, optionalLeaf: Bool = false) {
            self.detailed = detailed
            self.optionalRoot = optionalRoot
            self.optionalLeaf = optionalLeaf
        }
    }
}

extension RequiredBindingEvaluator.Field {
    private enum ComponentConcept {
        case selected(LosslessJSONValue)
        case skipped
        case unresolved
    }

    private static func selectedConcept(
        in root: RequiredBindingEvaluator.Object, choice: InheritedInvariantEvaluator.Member, remaining: inout Int
    ) -> LosslessJSONValue? {
        guard case .known(let occurrences) = choice.read(root, remaining: &remaining),
              occurrences.count == 1, let occurrence = occurrences.first, occurrence.representation == .object else {
            return nil
        }
        return .object(occurrence.members)
    }

    func evidence(
        in root: RequiredBindingEvaluator.Object,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        identifiers: inout RequiredBindingEvaluator.IdentifierUseCollection?,
        mode: RequiredBindingEvaluator.InspectionMode = .init(detailed: true)
    ) -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        if planActionCode != nil || documentRelationship {
            return nestedPrimitiveCodeEvidence(in: root, table: table, remaining: &remaining)
        }
        var values: [RequiredBindingEvaluator.Occurrence] = []
        let unresolved = inspect(in: root, table: table, remaining: &remaining, mode: mode, identifiers: &identifiers) {
            values.append($0)
        }
        return (values, unresolved)
    }

    func failureLocation(_ index: Int, resourceType: String) -> String {
        if documentRelationship {
            return resourceType + ".relatesTo[\(index)].code"
        }
        if identifierAggregate || identifierSlice != nil {
            return "\(resourceType).identifier[\(index)].use"
        }
        if componentAbsencePartition != nil || componentDataAbsentReason || componentSlice != nil {
            return "\(resourceType).component[\(index)]." + name
        }
        if quantityComparatorChoice != nil {
            return resourceType + ".valueQuantity.comparator"
        }
        if providerExtension != nil {
            return "\(resourceType).extension[\(index)].valueCode"
        }
        return resourceType + "." + name + (repeating ? "[\(index)]" : "")
    }

    // Separate traversal state and evidence recording without allocating an intermediate result.
    // swiftlint:disable:next function_parameter_count cyclomatic_complexity
    func inspect(
        in root: RequiredBindingEvaluator.Object,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        mode: RequiredBindingEvaluator.InspectionMode,
        identifiers: inout RequiredBindingEvaluator.IdentifierUseCollection?,
        record: (RequiredBindingEvaluator.Occurrence) -> Void
    ) -> Bool {
        if nestedPrimitive != nil {
            return inspectOrdinaryNestedCode(in: root, table: table, remaining: &remaining, mode: mode, record: record)
        }
        if documentRelationship {
            return inspectDocumentRelationships(in: root, table: table, remaining: &remaining, record: record)
        }
        if identifierAggregate || identifierSlice != nil {
            if identifiers == nil {
                identifiers = RequiredBindingEvaluator.IdentifierUseCollection(in: root, table: table, tableIndex: self.table, remaining: &remaining)
            }
            guard let identifiers, identifiers.tableIndex == self.table else {
                return true
            }
            return identifiers.inspect(slice: identifierSlice, record: record)
        }
        if let componentAbsencePartition {
            return componentAbsencePartition.inspect(in: root, table: table, remaining: &remaining, detailed: mode.detailed, record: record)
        }
        if componentDataAbsentReason || componentSlice != nil {
            return inspectComponents(in: root, table: table, remaining: &remaining, mode: mode, record: record)
        }
        if let rootValueChoice {
            return inspectChoice(in: root, choice: rootValueChoice, table: table, remaining: &remaining, detailed: mode.detailed, record: record)
        }
        if let quantityComparatorChoice {
            return RequiredBindingEvaluator.inspectQuantityComparator(
                in: root, choice: quantityComparatorChoice, table: table, remaining: &remaining, record: record
            )
        }
        if let providerExtension {
            return providerExtension.inspect(in: root, table: table, remaining: &remaining, record: record)
        }
        if mode.optionalRoot, remaining > 0, root[name] == nil, root[metadataName] == nil {
            return false
        }
        guard let values = occurrences(in: root, remaining: &remaining) else {
            return true
        }
        for (position, value) in values.enumerated() {
            record(RequiredBindingEvaluator.evaluate(
                value, index: position, kind: kind, table: table, remaining: &remaining, detailed: mode.detailed
            ))
        }
        return false
    }

    // swiftlint:disable:next function_parameter_count
    private func inspectChoice(
        in root: RequiredBindingEvaluator.Object,
        choice: InheritedInvariantEvaluator.Member,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        detailed: Bool,
        record: (RequiredBindingEvaluator.Occurrence) -> Void
    ) -> Bool {
        guard let concept = Self.selectedConcept(in: root, choice: choice, remaining: &remaining) else {
            return true
        }
        record(RequiredBindingEvaluator.evaluate(concept, index: 0, kind: kind, table: table, remaining: &remaining, detailed: detailed))
        return false
    }

    private func componentConcept(
        _ component: RequiredBindingEvaluator.Object,
        optionalAbsence: Bool,
        remaining: inout Int
    ) -> ComponentConcept {
        if let componentSlice {
            switch componentSlice.selection(component) {
            case .unresolved: return .unresolved
            case .nonmember: return .skipped
            case .member: break
            }
            guard let chosen = Self.selectedConcept(in: component, choice: componentSlice.valueChoice, remaining: &remaining) else {
                return .unresolved
            }
            return .selected(chosen)
        }
        if optionalAbsence, remaining > 0, component[name] == nil, component[metadataName] == nil,
           component["_code"] == nil, RequiredBindingEvaluator.literalConceptDiscriminator(component["code"]) != nil {
            return .skipped
        }
        guard let occurrences = occurrences(in: component, remaining: &remaining), let value = occurrences.first else {
            return .unresolved
        }
        return .selected(value)
    }

    private func inspectComponents(
        in root: RequiredBindingEvaluator.Object,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        mode: RequiredBindingEvaluator.InspectionMode,
        record: (RequiredBindingEvaluator.Occurrence) -> Void
    ) -> Bool {
        guard remaining > 0 || !mode.optionalRoot else {
            return true
        }
        let member = StructuralRuleEvaluator.Member(name: "component", repeating: true, wireKind: .object)
        guard case .known(let components) = member.occurrences(in: root, remaining: &remaining) else {
            return true
        }
        var selected = false
        var unresolved = false
        for (index, value) in components.enumerated() {
            guard member.wireKind.matches(value), let component = value.object, !StructuralRuleEvaluator.hasUnprovedModifierContext(component) else {
                unresolved = true
                continue
            }
            switch componentConcept(component, optionalAbsence: mode.optionalRoot, remaining: &remaining) {
            case .unresolved:
                unresolved = true
            case .skipped:
                continue
            case .selected(let concept):
                selected = true
                record(RequiredBindingEvaluator.evaluate(
                    concept, index: index, kind: kind, table: table, remaining: &remaining, detailed: mode.detailed
                ))
            }
        }
        return unresolved || (!selected && (!mode.optionalRoot || remaining <= 0))
    }
}
