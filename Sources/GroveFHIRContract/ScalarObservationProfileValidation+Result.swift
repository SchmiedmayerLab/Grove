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
    static func isMotionContext(_ component: ObservationComponent) -> Bool {
        component.code.coding?.contains { matches($0, motionCode) } == true
    }

    static func isLiteralCoding(_ value: LosslessJSONValue) -> Bool {
        guard let coding = value.object, coding["system"]?.string?.isEmpty == false, coding["code"]?.string?.isEmpty == false else {
            return false
        }
        return Set(coding.keys).isSubset(of: ["system", "code", "display"]) && coding.values.allSatisfy { $0.string?.isEmpty == false }
    }

    mutating func validateResult(_ observation: Observation, root: [String: LosslessJSONValue], adapter: Adapter) {
        validateQuantity(observation, written: root["valueQuantity"]?.object?["value"])
        if adapter == .healthKit {
            require(
                observation.code.coding?.contains {
                    $0.system == Canonicals.mobileMeasurementCodeSystem && $0.code?.value?.string == "sleep-stage"
                } != true,
                "healthkit-sleep-stage-1",
                "Observation.code",
                profile.isHeartRate ? "A scalar heart-rate result cannot carry the HealthKit sleep-stage coding"
                    : "An ordinary scalar cannot carry the HealthKit sleep-stage coding"
            )
        }
        validateResultPresence(observation, root: root)
        if let absent = observation.dataAbsentReason { validateAbsentReason(absent, location: "Observation.dataAbsentReason") }
        validateComponents(observation, root: root, adapter: adapter)
        for (index, range) in (observation.referenceRange ?? []).enumerated() {
            require(
                range.low != nil || range.high != nil || range.text != nil,
                "obs-3",
                "Observation.referenceRange[\(index)]",
                "A reference range requires low, high or text"
            )
        }
    }

    private mutating func validateResultPresence(_ observation: Observation, root: [String: LosslessJSONValue]) {
        let components = observation.component ?? []
        let memberPresent = !(observation.hasMember ?? []).isEmpty
        let directResult = observation.value != nil || observation.dataAbsentReason != nil
        let mobileResult = directResult || memberPresent || components.contains { $0.value != nil || $0.dataAbsentReason != nil }
        let absentReasonExclusive = observation.value == nil || observation.dataAbsentReason == nil
        require(
            mobileResult,
            "grove-mobile-result-1",
            "Observation",
            "An Observation requires a result, absent reason or member"
        )
        require(
            absentReasonExclusive,
            "obs-6",
            "Observation.dataAbsentReason",
            "Value and absent reason cannot coexist"
        )
        ruleEvidence?.recordResult(
            mobile: mobileResult,
            exclusive: absentReasonExclusive,
            vital: !components.isEmpty || memberPresent || directResult,
            root: root
        )
        if facts.constraintKeys.contains("grove-step-count-result-1") {
            require(
                observation.value != nil || observation.dataAbsentReason != nil,
                "grove-step-count-result-1",
                "Observation",
                "Step count requires a value or absent reason"
            )
        }
    }

    private mutating func validateComponents(_ observation: Observation, root: [String: LosslessJSONValue], adapter: Adapter) {
        let components = observation.component ?? []
        let writtenComponents = root["component"]?.array ?? []
        var motionCount = 0
        var panelCounts: [String: Int] = [:]
        for (index, component) in components.enumerated() {
            let location = "Observation.component[\(index)]"
            if facts.constraintKeys.contains("vs-3") {
                require(
                    component.value != nil || component.dataAbsentReason != nil,
                    "vs-3",
                    location,
                    "An imposed vital-sign component requires a value or absent reason"
                )
            }
            if observation.value != nil, component.code.coding?.isEmpty == false {
                if writtenComponents.indices.contains(index) {
                    validateRepeatedCoding(root["code"], componentCode: writtenComponents[index].object?["code"], location: location + ".code")
                } else {
                    pending("profile.obs-7-coverage", location + ".code")
                }
            }
            if let absent = component.dataAbsentReason { validateAbsentReason(absent, location: location + ".dataAbsentReason") }
            let panelComponent = validatePanelComponent(component, location: location, counts: &panelCounts)
            if adapter == .healthKit && Self.isMotionContext(component) {
                motionCount += 1
                validateMotionContext(component, location: location)
            } else if !panelComponent {
                pending("profile.component-coverage", location)
            }
        }
        validatePanelCardinalities(panelCounts, componentCount: components.count)
        if adapter == .healthKit {
            validateMotionContextSlice(observation, count: motionCount)
        }
    }

    private mutating func validateRepeatedCoding(_ observationCode: LosslessJSONValue?, componentCode: LosslessJSONValue?, location: String) {
        guard let observationCodings = observationCode?.object?["coding"]?.array,
              let componentCodings = componentCode?.object?["coding"]?.array else {
            pending("profile.obs-7-coverage", location)
            return
        }
        // FHIRPath intersect uses full Coding equality. The covered shape is the exact literal system/code/display
        // with no other fields or primitive metadata. LosslessJSONValue compares source strings by exact code points.
        let observationLiterals = observationCodings.filter(Self.isLiteralCoding)
        let componentLiterals = componentCodings.filter(Self.isLiteralCoding)
        if componentLiterals.contains(where: { observationLiterals.contains($0) }) {
            fail("obs-7", location, "A valued Observation cannot repeat its coding as a component")
        } else if observationLiterals.count != observationCodings.count || componentLiterals.count != componentCodings.count {
            pending("profile.obs-7-coverage", location)
        }
    }

    private mutating func validateMotionContextSlice(_ observation: Observation, count: Int) {
        let heartRateCode = CodingContract(system: Self.heartRateFacts.code.system, code: Self.heartRateFacts.code.code)
        require(
            count == 0 || observation.code.coding?.contains { Self.matches($0, heartRateCode) } == true,
            "healthkit-motion-context-1",
            "Observation.code",
            "A motion-context component requires the Observation to carry the heart-rate LOINC coding"
        )
        require(
            Self.heartRateFacts.healthKitMotionContextSlice.admits(count),
            "profile.motion-context",
            "Observation.component",
            "At most one motion-context slice is allowed"
        )
    }

    private mutating func validateMotionContext(_ component: ObservationComponent, location: String) {
        require(component.dataAbsentReason == nil, "profile.motion-context", location, "Motion context forbids an absent reason")
        if case .codeableConcept(let concept)? = component.value {
            let motionCodes = (concept.coding ?? [])
                .filter { $0.system?.value?.url.absoluteString.utf8.elementsEqual(Self.motionSystem.utf8) == true }
                .compactMap { $0.code?.value?.string }
            // This exact CodeSystem is complete. Other code systems in the concept still require coverage separately.
            require(
                !motionCodes.isEmpty && motionCodes.allSatisfy { code in
                    Self.heartRateFacts.healthKitMotionContextCodes.contains { $0.utf8.elementsEqual(code.utf8) }
                },
                "profile.motion-context-binding",
                location + ".valueCodeableConcept",
                "A HealthKit motion-context code is required"
            )
        } else {
            fail("profile.motion-context", location + ".value[x]", "Motion context requires CodeableConcept")
        }
    }

    private mutating func validateQuantity(_ observation: Observation, written: LosslessJSONValue?) {
        guard facts.value.maximum != 0 else {
            return // The lossless root shape checks the panel's forbidden value[x].
        }
        if let value = observation.value {
            if case .quantity(let quantity) = value, let contract = measurement.quantity,
                let comparator = facts.quantityComparator, let unit = facts.quantityUnit,
                let system = facts.quantitySystem, let code = facts.quantityCode {
                require(
                    comparator.admits(quantity.comparator == nil ? 0 : 1),
                    "profile.quantity-comparator",
                    "Observation.valueQuantity.comparator",
                    "The comparator is forbidden"
                )
                validateQuantityCoding(quantity, system: system, code: code, location: "Observation.valueQuantity")
                if let decimal = quantity.value?.value?.decimal {
                    if let domain = contract.valueDomain {
                        // A rounded model value cannot establish a domain decision for the original number.
                        if written?.isKept(as: .number(decimal.description)) == true {
                            require(
                                domain.contains(decimal),
                                "profile.quantity-domain",
                                "Observation.valueQuantity.value",
                                "The quantity is outside the documented value domain"
                            )
                        } else {
                            pending("profile.quantity-value", "Observation.valueQuantity.value")
                        }
                    }
                } else {
                    pending("profile.quantity-value", "Observation.valueQuantity.value")
                }
                if quantity.unit?.value?.string == nil && (unit.minimum > 0 || quantity.unit != nil) {
                    pending("profile.quantity-unit-primitive", "Observation.valueQuantity.unit")
                }
            } else {
                fail("profile.value-choice", "Observation.value[x]", "Only Quantity is admitted")
            }
        }
    }

    mutating func validateQuantityCoding(_ quantity: Quantity, system: String, code: String, location: String) {
        require(
            quantity.system?.value?.url.absoluteString.utf8.elementsEqual(system.utf8) == true
                && quantity.code?.value?.string.utf8.elementsEqual(code.utf8) == true,
            "profile.quantity-unit",
            location,
            "The fixed UCUM system and unit code are required"
        )
    }

    private mutating func validateAbsentReason(_ concept: CodeableConcept, location: String) {
        require(
            concept.coding?.contains { coding in
                coding.system?.value?.url.absoluteString.utf8.elementsEqual(Self.absentSystem.utf8) == true
                    && Self.absentCodes.contains(where: { code in coding.code?.value?.string.utf8.elementsEqual(code.utf8) == true })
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
                valueSet: facts.healthKitSourceType.valueSet,
                known: facts.healthKitSourceCodes,
                incompatible: facts.componentSlices.isEmpty ? [] :
                    Self.heartRateFacts.healthKitHeartRateSourceCodes
                    + GeneratedProfileValidation.scalarProfiles.values.flatMap(\.healthKitSourceCodes)
            )
        case .withings:
            guard let provider = facts.withingsProvider, let sourceType = facts.withingsSourceType else {
                pending("profile.unsupported-claim", "Observation.meta.profile")
                return
            }
            require(observation.issued == nil, "profile.adapter-issued", "Observation.issued", "Withings forbids issued")
            validateRequiredCode(
                extensions,
                url: Canonicals.providerExtension,
                valueSet: provider.valueSet,
                known: ["withings"],
                fixed: provider.fixedCode
            )
            validateRequiredCode(
                extensions,
                url: Canonicals.providerSourceTypeExtension,
                valueSet: sourceType.valueSet,
                known: facts.withingsSourceCodes,
                incompatible: facts.componentSlices.isEmpty ? [] :
                    Self.heartRateFacts.withingsHeartRateSourceCodes
                    + GeneratedProfileValidation.scalarProfiles.values.flatMap(\.withingsSourceCodes)
                    + facts.withingsPanelMemberCodes
            )
        }
    }

    private mutating func validateRequiredCode(
        _ extensions: [ModelsR4.Extension],
        url: FHIRPrimitive<FHIRURI>,
        valueSet: String,
        known: [String],
        fixed: String? = nil,
        incompatible: [String] = []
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
        } else {
            let supportedSource = known.contains { $0.utf8.elementsEqual(code.utf8) }
            if !supportedSource && incompatible.contains(where: { $0.utf8.elementsEqual(code.utf8) }) {
                fail("profile.source-dispatch", "Observation.extension", "The pinned producer catalog excludes this source token for the panel")
                return
            }
            if let complete = requiredCodeSets[valueSet] {
                let admitted = complete.contains(Data(code.utf8))
                require(
                    admitted,
                    "profile.required-binding",
                    "Observation.extension",
                    "The extension code is outside its required value set"
                )
                if admitted && !supportedSource {
                    pending("profile.source-dispatch", "Observation.extension")
                }
            } else if !supportedSource {
                pending("profile.required-terminology", "Observation.extension")
            }
        }
    }
}
