//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

extension ScalarObservationProfileValidation {
    private func panelSlices(for component: ObservationComponent) -> [GeneratedProfileValidation.PanelComponentFacts] {
        facts.componentSlices.filter { slice in
            let expected = CodingContract(system: slice.code.system, code: slice.code.code)
            return component.code.coding?.contains { Self.matches($0, expected) } == true
        }
    }

    mutating func validatePanelComponent(
        _ component: ObservationComponent,
        location: String,
        counts: inout [String: Int]
    ) -> Bool {
        let matched = panelSlices(for: component)
        guard !matched.isEmpty else {
            return false
        }
        for slice in matched {
            counts[slice.id, default: 0] += 1
        }
        guard matched.count == 1, let slice = matched.first else {
            fail("profile.panel-component-ambiguous", location + ".code", "A component matches multiple named panel slices")
            return true
        }
        let expected = CodingContract(system: slice.code.system, code: slice.code.code)
        let codingCount = (component.code.coding ?? []).filter { Self.matches($0, expected) }.count
        require(
            slice.codeSlice.admits(codingCount),
            "profile.panel-component-code",
            location + ".code.coding",
            "The imposed profile requires a single named component coding"
        )
        validatePanelResult(component, slice: slice, location: location)
        return true
    }

    mutating func validatePanelCardinalities(_ counts: [String: Int], componentCount: Int) {
        guard let cardinality = facts.componentCardinality else {
            return
        }
        require(cardinality.admits(componentCount), "profile.panel-component-count", "Observation.component", "The panel requires its components")
        for slice in facts.componentSlices {
            require(
                slice.cardinality.admits(counts[slice.id] ?? 0),
                "profile.panel-component-slice",
                "Observation.component",
                "The panel requires exactly one \(slice.id) component"
            )
        }
    }

    private mutating func validatePanelResult(
        _ component: ObservationComponent, slice: GeneratedProfileValidation.PanelComponentFacts, location: String
    ) {
        require(
            slice.dataAbsentReason.admits(component.dataAbsentReason == nil ? 0 : 1),
            "profile.panel-absent-reason",
            location + ".dataAbsentReason",
            "The named component has one optional absent reason"
        )
        guard let value = component.value else {
            return // The inherited vs-3 check requires a value or an absent reason.
        }
        guard case .quantity(let quantity) = value else {
            fail("profile.panel-component-value", location + ".value[x]", "The named component requires Quantity")
            return
        }
        let path = location + ".valueQuantity"
        validateQuantityCoding(quantity, system: slice.quantitySystem, code: slice.quantityCode, location: path)
        require(
            slice.quantityComparator.admits(quantity.comparator == nil ? 0 : 1),
            "profile.quantity-comparator",
            path + ".comparator",
            "The named component must meet its comparator cardinality"
        )
        if quantity.comparator != nil {
            pending("profile.quantity-comparator-coverage", path + ".comparator")
        }
        if quantity.value?.value == nil { pending("profile.quantity-value", path + ".value") }
        if quantity.unit?.value?.string == nil { pending("profile.quantity-unit-primitive", path + ".unit") }
        if component.dataAbsentReason != nil {
            pending("profile.component-result-coverage", location + ".dataAbsentReason")
        }
    }

    mutating func checkPanelComponentShapes(_ root: [String: LosslessJSONValue], components: [ObservationComponent]) {
        let written = root["component"]?.array ?? []
        for (index, component) in components.enumerated() {
            let matched = panelSlices(for: component)
            guard matched.count == 1, let slice = matched.first else {
                continue
            }
            let location = "Observation.component[\(index)]"
            guard written.indices.contains(index), let members = written[index].object else {
                pending("profile.model-content", location)
                continue
            }
            checkMembers(members, allowed: ["code", "valueQuantity", "dataAbsentReason"], location: location)
            checkConcept(members["code"], expected: CodingContract(system: slice.code.system, code: slice.code.code), location: location + ".code")
            checkAbsentShape(members["dataAbsentReason"], location: location + ".dataAbsentReason")
            let choices = Self.valueChoices(members)
            require(
                slice.value.admits(choices.count) && choices.isSubset(of: ["valueQuantity"]),
                "profile.panel-component-value",
                location + ".value[x]",
                "The named component admits only the specified Quantity choice"
            )
            if let quantity = members["valueQuantity"]?.object {
                checkQuantityMembers(
                    quantity,
                    allowed: ["value", "system", "unit", "code", "comparator"],
                    required: [
                        ("value", slice.quantityValue.minimum), ("unit", slice.quantityUnit.minimum),
                        ("system", slice.quantitySystemCardinality.minimum), ("code", slice.quantityCodeCardinality.minimum)
                    ],
                    location: location + ".valueQuantity"
                )
            }
        }
    }
}
