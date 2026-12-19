//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

extension HeartRateProfileValidation {
    mutating func validateResult(_ observation: Observation, adapter: Adapter) {
        validateQuantity(observation)
        if adapter == .healthKit {
            require(
                observation.code.coding?.contains {
                    $0.system == Canonicals.mobileMeasurementCodeSystem && $0.code?.value?.string == "sleep-stage"
                } != true,
                "healthkit-sleep-stage-1",
                "Observation.code",
                "A scalar heart-rate result cannot carry the HealthKit sleep-stage coding"
            )
        }
        let components = observation.component ?? []
        require(
            observation.value != nil || observation.dataAbsentReason != nil || !(observation.hasMember ?? []).isEmpty
                || components.contains { $0.value != nil || $0.dataAbsentReason != nil },
            "grove-mobile-result-1",
            "Observation",
            "An Observation requires a result, absent reason or member"
        )
        require(
            observation.value == nil || observation.dataAbsentReason == nil,
            "obs-6",
            "Observation.dataAbsentReason",
            "Value and absent reason cannot coexist"
        )
        if let absent = observation.dataAbsentReason { validateAbsentReason(absent, location: "Observation.dataAbsentReason") }
        validateComponents(observation, adapter: adapter)
        for (index, range) in (observation.referenceRange ?? []).enumerated() {
            require(
                range.low != nil || range.high != nil || range.text != nil,
                "obs-3",
                "Observation.referenceRange[\(index)]",
                "A reference range requires low, high or text"
            )
        }
    }

    private mutating func validateComponents(_ observation: Observation, adapter: Adapter) {
        let components = observation.component ?? []
        var motionCount = 0
        for (index, component) in components.enumerated() {
            let location = "Observation.component[\(index)]"
            require(
                component.value != nil || component.dataAbsentReason != nil,
                "vs-3",
                location,
                "An imposed vital-sign component requires a value or absent reason"
            )
            if observation.value != nil, let coding = component.code.coding,
                coding.contains(where: { (observation.code.coding ?? []).contains($0) }) {
                fail("obs-7", location + ".code", "A valued Observation cannot repeat its coding as a component")
            }
            if let absent = component.dataAbsentReason { validateAbsentReason(absent, location: location + ".dataAbsentReason") }
            if adapter == .healthKit && component.code.coding?.contains(where: { matches($0, Self.motionCode) }) == true {
                motionCount += 1
                validateMotionContext(component, location: location)
            } else {
                pending("profile.component-coverage", location)
            }
        }
        require(
            Self.facts.healthKitMotionContextSlice.admits(motionCount),
            "profile.motion-context",
            "Observation.component",
            "At most one motion-context slice is allowed"
        )
    }

    private mutating func validateMotionContext(_ component: ObservationComponent, location: String) {
        require(component.dataAbsentReason == nil, "profile.motion-context", location, "Motion context forbids an absent reason")
        if case .codeableConcept(let concept)? = component.value {
            require(
                concept.coding?.contains {
                    $0.system?.value?.url.absoluteString == Self.motionSystem
                        && Self.facts.healthKitMotionContextCodes.contains($0.code?.value?.string ?? "")
                } == true,
                "profile.motion-context-binding",
                location + ".valueCodeableConcept",
                "A HealthKit motion-context code is required"
            )
        } else {
            fail("profile.motion-context", location + ".value[x]", "Motion context requires CodeableConcept")
        }
    }

    private mutating func validateQuantity(_ observation: Observation) {
        if let value = observation.value {
            if case .quantity(let quantity) = value, let contract = Self.measurement.quantity {
                require(
                    Self.facts.quantityComparator.admits(quantity.comparator == nil ? 0 : 1),
                    "profile.quantity-comparator",
                    "Observation.valueQuantity.comparator",
                    "The comparator is forbidden"
                )
                require(
                    quantity.system?.value?.url.absoluteString == Self.facts.quantitySystem
                        && quantity.code?.value?.string == Self.facts.quantityCode,
                    "profile.quantity-unit",
                    "Observation.valueQuantity",
                    "The fixed UCUM system and unit code are required"
                )
                if let decimal = quantity.value?.value?.decimal {
                    if let domain = contract.valueDomain {
                        require(
                            domain.contains(decimal),
                            "profile.quantity-domain",
                            "Observation.valueQuantity.value",
                            "The quantity is outside the documented value domain"
                        )
                    }
                } else {
                    pending("profile.quantity-value", "Observation.valueQuantity.value")
                }
                if quantity.unit?.value?.string == nil { pending("profile.quantity-unit-primitive", "Observation.valueQuantity.unit") }
            } else {
                fail("profile.value-choice", "Observation.value[x]", "Only Quantity is admitted")
            }
        }
    }

    private mutating func validateAbsentReason(_ concept: CodeableConcept, location: String) {
        require(
            concept.coding?.contains {
                $0.system?.value?.url.absoluteString == Self.absentSystem && Self.absentCodes.contains($0.code?.value?.string ?? "")
            } == true,
            "profile.data-absent-reason-binding",
            location,
            "A code in the required R4 data-absent-reason value set is required"
        )
    }

    mutating func validateExtensions(_ observation: Observation, adapter: Adapter) {
        let extensions = observation.extension ?? []
        var singletonURLs = [Canonicals.writerRecordVersion, Canonicals.recordingMethod]
        switch adapter {
        case .mobile: break
        case .healthKit: singletonURLs.append(Canonicals.healthKitSourceTypeExtension)
        case .withings: singletonURLs += [Canonicals.providerExtension, Canonicals.providerSourceTypeExtension]
        }
        for url in singletonURLs {
            let count = extensions.filter { $0.url == url }.count
            require(count <= 1, "profile.extension-slice", "Observation.extension", "An identified singleton extension is repeated")
        }
        switch adapter {
        case .mobile: break
        case .healthKit:
            require(observation.issued == nil, "profile.adapter-issued", "Observation.issued", "HealthKit forbids issued")
            validateRequiredCode(
                extensions,
                url: Canonicals.healthKitSourceTypeExtension,
                valueSet: Self.facts.healthKitSourceType.valueSet,
                known: Self.facts.healthKitHeartRateSourceCodes
            )
        case .withings:
            require(observation.issued == nil, "profile.adapter-issued", "Observation.issued", "Withings forbids issued")
            validateRequiredCode(
                extensions,
                url: Canonicals.providerExtension,
                valueSet: Self.facts.withingsProvider.valueSet,
                known: ["withings"],
                fixed: Self.facts.withingsProvider.fixedCode
            )
            validateRequiredCode(
                extensions,
                url: Canonicals.providerSourceTypeExtension,
                valueSet: Self.facts.withingsSourceType.valueSet,
                known: Self.facts.withingsHeartRateSourceCodes
            )
        }
    }

    private mutating func validateRequiredCode(
        _ extensions: [ModelsR4.Extension],
        url: FHIRPrimitive<FHIRURI>,
        valueSet: String,
        known: [String],
        fixed: String? = nil
    ) {
        let matching = extensions.filter { $0.url == url }
        guard matching.count == 1, let ext = matching.first else {
            fail("profile.required-extension", "Observation.extension", "Exactly one \(url.value?.url.absoluteString ?? "") is required")
            return
        }
        guard case .code(let primitive)? = ext.value else {
            fail("profile.extension-value", "Observation.extension", "The source extension requires valueCode")
            return
        }
        guard let code = primitive.value?.string else {
            pending("profile.extension-primitive", "Observation.extension")
            return
        }
        require((ext.extension ?? []).isEmpty, "ext-1", "Observation.extension", "A valued extension cannot contain child extensions")
        if let fixed {
            require(
                code.utf8.elementsEqual(fixed.utf8), "profile.extension-value", "Observation.extension", "The required extension has a fixed code"
            )
        } else if let complete = requiredCodeSets[valueSet] {
            require(
                complete.contains(Data(code.utf8)),
                "profile.required-binding",
                "Observation.extension",
                "The extension code is outside its required value set"
            )
        } else if !known.contains(where: { $0.utf8.elementsEqual(code.utf8) }) {
            pending("profile.required-terminology", "Observation.extension")
        }
    }
}
