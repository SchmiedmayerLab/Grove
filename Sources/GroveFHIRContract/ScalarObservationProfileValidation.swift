//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

/// Direct checks shared by ordinary Mobile scalar observations and their HealthKit and Withings claims.
struct ScalarObservationProfileValidation {
    static let heartRateFacts = GeneratedProfileValidation.heartRate
    static let absentSystem = "http://terminology.hl7.org/CodeSystem/data-absent-reason"
    static let absentCodes: Set<String> = [
        "unknown", "asked-unknown", "temp-unknown", "not-asked", "asked-declined", "masked", "not-applicable", "unsupported", "as-text",
        "error", "not-a-number", "negative-infinity", "positive-infinity", "not-performed", "not-permitted"
    ]
    static let motionSystem = "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-heart-rate-motion-context"
    static let motionCode = CodingContract(system: heartRateFacts.healthKitMotionContext.system, code: heartRateFacts.healthKitMotionContext.code)
    let profile: ScalarObservationProfile
    var measurement: MeasurementContract { profile.measurement }
    var facts: GeneratedProfileValidation.ObservationProfileFacts { profile.facts }
    let requiredCodeSets: [String: Set<Data>]
    let references: ExchangeGraph.ReferenceResolutionContext?
    let targetProofs: GraphTargetProfileProofs?
    var ruleEvidence: HeartRateRuleEvidence.Recorder?
    private(set) var errors: [ProducerDiagnostic] = []
    private(set) var unresolved: [ProducerDiagnostic] = []
    init(
        profile: ScalarObservationProfile,
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext? = nil,
        targetProofs: GraphTargetProfileProofs? = nil
    ) {
        self.profile = profile
        self.requiredCodeSets = requiredCodeSets
        self.references = references
        self.targetProofs = targetProofs
    }

    static func matches(_ coding: Coding, _ contract: CodingContract) -> Bool {
        coding.system?.value?.url.absoluteString.utf8.elementsEqual(contract.system.utf8) == true
            && coding.code?.value?.string.utf8.elementsEqual(contract.code.utf8) == true
    }

    mutating func validate(_ observation: Observation, root: [String: LosslessJSONValue], adapter: ScalarObservationProfile.Adapter) {
        do { try ExchangeGraph.validateObservationProfileClaim(observation) } catch { errors.append(error.diagnostic) }
        validateMeasurement(observation, root: root)
        validateIdentifiers(observation, adapter: adapter)
        validateSubject(observation.subject)
        let dateTime = WrittenFHIRInstant.parse(root["effectiveDateTime"]?.string)
        let period = WrittenFHIRPeriod(root["effectivePeriod"])
        validateEffective(observation, root: root, dateTime: dateTime, written: period)
        validateResult(observation, root: root, adapter: adapter)
        validateExtensions(observation, adapter: adapter)
        validateSimpleShape(root, observation: observation, adapter: adapter, dateTime: dateTime, period: period)
    }

    private mutating func validateMeasurement(_ observation: Observation, root: [String: LosslessJSONValue]) {
        let code = observation.code.coding ?? []
        let primary = CodingContract(system: facts.code.system, code: facts.code.code)
        let primaryCount = code.filter { Self.matches($0, primary) }.count
        ruleEvidence?.recordPrimary(
            written: root["code"],
            typedCount: code.count,
            typedPrimaryCount: primaryCount,
            primary: primary,
            typedMatches: { Self.matches(code[$0], primary) }
        )
        require(
            facts.codeSlice?.admits(primaryCount) ?? (primaryCount > 0),
            profile.isHeartRate ? "profile.heart-rate-code" : "profile.measurement-code",
            "Observation.code.coding",
            profile.isHeartRate ? "The imposed HeartRateCode slice requires exactly one heart-rate LOINC coding"
                : "The measurement requires its declared primary coding"
        )
        require(
            !code.isEmpty
                && code.allSatisfy { coding in
                    guard let system = coding.system?.value?.url.absoluteString else {
                        return false
                    }
                    return system == "http://loinc.org" || system == "urn:iso:std:iso:11073:10101" || isGroveSystem(system)
                },
            "grove-mobile-code-system-1",
            "Observation.code",
            "Every measurement coding names an admitted system"
        )
        if let category = measurement.category, let categorySlice = facts.categorySlice {
            let categories = observation.category ?? []
            let vital = categories.filter { $0.coding?.contains { Self.matches($0, category) } == true }
            require(
                categorySlice.admits(vital.count) && facts.categoryCardinality.admits(categories.count),
                "profile.vital-sign-category",
                "Observation.category",
                "The imposed VSCat slice requires one vital-signs category"
            )
            let mixedVitalCoding = vital.contains { $0.coding?.allSatisfy { Self.matches($0, category) } != true }
            if mixedVitalCoding {
                pending("profile.slice-coverage", "Observation.category.coding")
            }
            if profile.isHeartRate, mixedVitalCoding || vital.count != categories.count,
               StructuralRuleEvaluator.modifierContextIsKnown(.object(root)) {
                validateWrittenHeartRateCategories(root["category"], category: category)
            }
        }
        validateBodySiteAndMethod(observation)
    }

    private mutating func validateWrittenHeartRateCategories(_ written: LosslessJSONValue?, category: CodingContract) {
        guard let concepts = written?.array else {
            return
        }
        for (index, value) in concepts.enumerated() {
            let location = "Observation.category[\(index)]"
            switch RequiredBindingEvaluator.literalConceptSelection(value, system: category.system, code: category.code) {
            case .member:
                continue
            case .nonmember:
                rejectHeartRateCategoryPattern(at: location)
            case .unresolved:
                validateWrittenHeartRateCategoryCodings(value, category: category, location: location)
            }
        }
    }

    private mutating func validateWrittenHeartRateCategoryCodings(_ value: LosslessJSONValue, category: CodingContract, location: String) {
        guard let concept = value.object, concept.keys.allSatisfy({ $0 == "coding" || $0 == "text" }),
              concept["text"] == nil || concept["text"]?.string?.isEmpty == false,
              let codings = concept["coding"]?.array, codings.count > 1 else {
            return
        }
        let classifications = codings.map { coding -> RequiredBindingEvaluator.Membership in
            guard let object = coding.object, coding.isLiteralCoding else {
                return .unresolved
            }
            return RequiredBindingEvaluator.literalCodingSelection(object, system: category.system, code: category.code)
        }
        guard !classifications.contains(.unresolved) else {
            return
        }
        guard classifications.contains(.member) else {
            rejectHeartRateCategoryPattern(at: location)
            return
        }
        for index in classifications.indices where classifications[index] == .nonmember {
            let field = codings[index].object?["system"]?.hasExactString(category.system) == true ? "code" : "system"
            errors.append(WearableProfileValidator.diagnostic(
                "profile.vital-sign-category-fixed-coding",
                "\(location).coding[\(index)].\(field)",
                "Every coding in the R4 vital-signs category slice must use its fixed system and code"
            ))
        }
    }

    private mutating func rejectHeartRateCategoryPattern(at location: String) {
        errors.append(WearableProfileValidator.diagnostic(
            "profile.heart-rate-category-pattern", location, "The mobile heart-rate category must contain the vital-signs coding"
        ))
    }

    private mutating func validateBodySiteAndMethod(_ observation: Observation) {
        for (concept, key) in [(observation.bodySite, "bodySite"), (observation.method, "method")] {
            guard let concept else {
                continue
            }
            let codings = concept.coding ?? []
            require(
                !codings.isEmpty
                    && codings.allSatisfy { coding in
                        guard let system = coding.system?.value?.url.absoluteString else {
                            return false
                        }
                        return system == "http://snomed.info/sct" || (key == "method" && isGroveSystem(system))
                    },
                key == "bodySite" ? "grove-mobile-body-site-1" : "grove-mobile-method-1",
                "Observation." + key,
                "All codings must name a system admitted by the Mobile invariant"
            )
            pending("profile.additional-terminology", "Observation." + key)
        }
    }
}


extension ScalarObservationProfileValidation {
    private mutating func validateIdentifiers(_ observation: Observation, adapter: ScalarObservationProfile.Adapter) {
        var tokens: Set<[String]> = []
        var roles: [String: Int] = [:]
        var syncCount = 0
        for identifier in observation.identifier ?? [] {
            guard let system = identifier.system?.value?.url.absoluteString, let value = identifier.value?.value?.string else {
                pending("profile.identifier-primitive", "Observation.identifier")
                continue
            }
            require(
                tokens.insert([system, value]).inserted,
                "grove-identifier-token-1",
                "Observation.identifier",
                "Identifier system and value pairs must be distinct"
            )
            let codings = identifier.type?.coding ?? []
            let roleCodings = codings.filter { $0.system?.value?.url.absoluteString == Canonicals.identifierRoleCodeSystemValue }
            require(
                roleCodings.count <= 1,
                "grove-identifier-role-coding-1",
                "Observation.identifier.type",
                "At most one Grove role coding per identifier"
            )
            for role in roleCodings.compactMap({ $0.code?.value?.string }) {
                roles[role, default: 0] += 1
                if ["source-record", "source-output", "writer-record"].contains(role) {
                    require(
                        ExchangeIdentity.isCanonicalOpaqueIdentifierValue(value),
                        "grove-opaque-identifier-value-1",
                        "Observation.identifier.value",
                        "A Grove opaque identifier requires a canonical v0 identity value"
                    )
                }
            }
            if codings.contains(where: {
                $0.system == HealthKitContract.syncIdentifierTypeSystem
                    && $0.code?.value?.string == HealthKitContract.syncIdentifierTypeCode
            }) {
                syncCount += 1
                if adapter == .healthKit {
                    require(
                        system.range(of: #"^.+/healthkit-sync-identifier/[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil,
                        "healthkit-sync-identifier-system-1",
                        "Observation.identifier.system",
                        "Invalid HealthKit sync identifier system"
                    )
                }
            }
        }
        validateIdentifierSlices(observation, roles: roles, syncCount: syncCount, adapter: adapter)
    }

    private mutating func validateIdentifierSlices(
        _ observation: Observation, roles: [String: Int], syncCount: Int, adapter: ScalarObservationProfile.Adapter
    ) {
        require(
            (observation.identifier ?? []).count >= 2,
            "profile.identifier-slices",
            "Observation.identifier",
            "At least two identifiers are required"
        )
        for (role, cardinality) in [("source-record", facts.sourceRecord), ("source-output", facts.sourceOutput)] {
            require(
                cardinality.admits(roles[role] ?? 0),
                "profile.identifier-slices",
                "Observation.identifier",
                "Exactly one \(role) slice is required"
            )
        }
        require(
            (roles["writer-record"] ?? 0) <= 1,
            "profile.identifier-slices",
            "Observation.identifier",
            "At most one writer-record slice is allowed"
        )
        let writerCount = (observation.extension ?? []).filter { $0.url == Canonicals.writerRecordVersion }.count
        let hasWriter = roles["writer-record"] == 1
        require(
            writerCount == 0 || hasWriter,
            "grove-writer-version-requires-identity-1",
            "Observation.identifier",
            "A writer version requires its identity"
        )
        if adapter == .healthKit {
            require(
                (writerCount > 0) == hasWriter,
                "healthkit-writer-record-1",
                "Observation.extension",
                "The writer identity and version occur together"
            )
            require(
                syncCount <= 1 && (syncCount == 0 || hasWriter),
                "healthkit-sync-identifier-1",
                "Observation.identifier",
                "A single sync identifier requires a writer identity"
            )
        }
    }
}

extension ScalarObservationProfileValidation {
    private mutating func validateSubject(_ subject: Reference?) {
        guard let subject else {
            fail("profile.subject", "Observation.subject", "A Patient subject is required")
            return
        }
        let reference = subject.reference?.value?.string
        let type = subject.type?.value?.url.absoluteString
        let identifier = subject.identifier
        let logical =
            reference == nil && type == "Patient" && identifier != nil
            && identifier?.system?.value?.url.absoluteString.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) != nil
            && identifier?.value?.value != nil
        require(
            (reference != nil && identifier == nil) || logical,
            "grove-patient-reference-shape-1",
            "Observation.subject",
            "A literal reference or a typed Patient business identifier is required"
        )
        if let reference {
            if reference.hasPrefix("Patient/") {
                require(
                    type == nil || type == "Patient" || type == "http://hl7.org/fhir/StructureDefinition/Patient",
                    "profile.subject",
                    "Observation.subject.type",
                    "A Patient reference cannot declare another type"
                )
            }
            checkReferenceTarget(subject, expected: .patient, location: "Observation.subject")
        }
    }

    private mutating func validateEffective(
        _ observation: Observation,
        root: [String: LosslessJSONValue],
        dateTime: WrittenFHIRInstant.ParseResult,
        written: WrittenFHIRPeriod
    ) {
        switch observation.effective {
        case .dateTime:
            require(
                facts.effectiveTypes.contains(.dateTime),
                "profile.effective-choice",
                "Observation.effective[x]",
                "The profile does not admit dateTime"
            )
            let text = root["effectiveDateTime"]?.string
            validateTimestamp(text, parsed: dateTime, location: "Observation.effectiveDateTime")
        case .period(let period):
            require(
                facts.effectiveTypes.contains(.period),
                "profile.effective-choice",
                "Observation.effective[x]",
                "The profile does not admit Period"
            )
            validateTimestamp(written.startText, parsed: written.start, location: "Observation.effectivePeriod.start")
            if period.end != nil {
                validateTimestamp(written.endText, parsed: written.end, location: "Observation.effectivePeriod.end")
            }
        default: fail("profile.effective-choice", "Observation.effective[x]", "A dateTime or Period is required")
        }
        errors += written.diagnostics(strict: facts.constraintKeys.contains("grove-step-count-period-1"), location: "Observation.effectivePeriod")
        if observation.issued != nil {
            let text = root["issued"]?.string
            validateTimestamp(text, parsed: WrittenFHIRInstant.parse(text), location: "Observation.issued")
        }
    }

    private mutating func validateTimestamp(_ text: String?, parsed: WrittenFHIRInstant.ParseResult, location: String) {
        guard let text else {
            pending("profile.time-primitive", location)
            return
        }
        require(text.utf8.contains(84), "grove-mobile-effective-1", location, "A time of day is required")
        guard text.utf8.contains(84) else {
            return
        }
        switch parsed {
        case .unavailable:
            pending("profile.time-lexical", location)
        case .invalidDate:
            fail("profile.time-lexical", location, "Invalid Gregorian date")
        case .exact:
            break
        }
    }

    func isGroveSystem(_ system: String) -> Bool { system.hasPrefix("https://grovealliance.org/fhir/") && system.contains("/CodeSystem/") }
    mutating func require(_ condition: Bool, _ code: String, _ location: String, _ reason: String) {
        if !condition { fail(code, location, reason) }
    }

    mutating func fail(_ code: String, _ location: String, _ reason: String) {
        errors.append(WearableProfileValidator.diagnostic(code, location, reason))
    }

    mutating func pending(_ code: String, _ location: String) {
        unresolved.append(WearableProfileValidator.diagnostic(code, location, "This feature requires official validation"))
    }
}
