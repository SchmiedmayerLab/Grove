//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

/// Direct checks shared by Mobile heart rate and its HealthKit and Withings adapter claims.
struct HeartRateProfileValidation {
    enum Adapter {
        case mobile
        case healthKit
        case withings
    }
    static let measurement = MeasurementCatalog.heartRate
    static let facts = GeneratedProfileValidation.heartRate
    static let absentSystem = "http://terminology.hl7.org/CodeSystem/data-absent-reason"
    static let absentCodes: Set<String> = [
        "unknown", "asked-unknown", "temp-unknown", "not-asked", "asked-declined", "masked", "not-applicable", "unsupported", "as-text",
        "error", "not-a-number", "negative-infinity", "positive-infinity", "not-performed", "not-permitted"
    ]
    static let motionSystem = "https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-heart-rate-motion-context"
    static let motionCode = CodingContract(system: facts.healthKitMotionContext.system, code: facts.healthKitMotionContext.code)
    let requiredCodeSets: [String: Set<Data>]
    let references: ExchangeGraph.ReferenceResolutionContext?
    private(set) var errors: [ProducerDiagnostic] = []
    private(set) var unresolved: [ProducerDiagnostic] = []
    init(requiredCodeSets: [String: Set<Data>], references: ExchangeGraph.ReferenceResolutionContext? = nil) {
        self.requiredCodeSets = requiredCodeSets
        self.references = references
    }
    mutating func validate(_ observation: Observation, written: LosslessJSONValue) {
        guard let root = written.object, let adapter = adapter(of: observation, root: root) else {
            pending("profile.unsupported-claim", "Observation.meta.profile")
            return
        }
        validateMeasurement(observation)
        validateIdentifiers(observation, adapter: adapter)
        validateSubject(observation.subject)
        validateEffective(observation)
        validateResult(observation, adapter: adapter)
        validateExtensions(observation, adapter: adapter)
        validateSimpleShape(root, observation: observation, adapter: adapter)
    }

    private mutating func adapter(of observation: Observation, root: [String: LosslessJSONValue]) -> Adapter? {
        guard let profiles = root["meta"]?.object?["profile"]?.array else {
            return nil
        }
        let written = profiles.compactMap(\.string)
        guard written.count == profiles.count, Set(written).count == written.count,
            Self.measurement.profile.value?.url.absoluteString == Self.facts.mobileProfile
        else {
            return nil
        }
        let claimed = Set(written)
        let adapter: Adapter?
        if claimed == [Self.facts.mobileProfile] {
            adapter = .mobile
        } else if claimed == [Self.facts.mobileProfile, Self.facts.healthKitProfile] {
            adapter = .healthKit
        } else if claimed == [Self.facts.mobileProfile, Self.facts.withingsProfile] {
            adapter = .withings
        } else {
            adapter = nil
        }
        if adapter != nil {
            do { try ExchangeGraph.validateObservationProfileClaim(observation) } catch { errors.append(error.diagnostic) }
        }
        return adapter
    }

    private mutating func validateMeasurement(_ observation: Observation) {
        let code = observation.code.coding ?? []
        let primary = CodingContract(system: Self.facts.code.system, code: Self.facts.code.code)
        let primaryCount = code.filter { matches($0, primary) }.count
        require(
            Self.facts.codeSlice.admits(primaryCount),
            "profile.heart-rate-code",
            "Observation.code.coding",
            "The imposed HeartRateCode slice requires exactly one heart-rate LOINC coding"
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
        if let catalogCategory = Self.measurement.category {
            let category = CodingContract(
                system: Self.facts.category.system,
                code: Self.facts.category.code,
                display: catalogCategory.display
            )
            let categories = observation.category ?? []
            let vital = categories.filter { $0.coding?.contains { matches($0, category) } == true }
            require(
                Self.facts.categorySlice.admits(vital.count),
                "profile.vital-sign-category",
                "Observation.category",
                "The imposed VSCat slice requires one vital-signs category"
            )
            if vital.contains(where: { $0.coding?.allSatisfy { matches($0, category) } != true }) {
                pending("profile.slice-coverage", "Observation.category.coding")
            }
        }
        validateBodySiteAndMethod(observation)
    }

    private mutating func validateBodySiteAndMethod(_ observation: Observation) {
        for (concept, key) in [(observation.bodySite, "bodySite"), (observation.method, "method")] {
            guard let concept else { continue }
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

    private mutating func validateIdentifiers(_ observation: Observation, adapter: Adapter) {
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
        _ observation: Observation, roles: [String: Int], syncCount: Int, adapter: Adapter
    ) {
        require(
            (observation.identifier ?? []).count >= 2,
            "profile.identifier-slices",
            "Observation.identifier",
            "At least two identifiers are required"
        )
        for (role, cardinality) in [("source-record", Self.facts.sourceRecord), ("source-output", Self.facts.sourceOutput)] {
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

extension HeartRateProfileValidation {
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

    private mutating func validateEffective(_ observation: Observation) {
        switch observation.effective {
        case .dateTime(let time): validateTimestamp(time.value?.description, location: "Observation.effectiveDateTime")
        case .period(let period):
            validateTimestamp(period.start?.value?.description, location: "Observation.effectivePeriod.start")
            if let end = period.end {
                validateTimestamp(end.value?.description, location: "Observation.effectivePeriod.end")
                if let start = period.start?.value, let end = end.value, start.description.contains("T"), end.description.contains("T") {
                    if let startKey = exactTimeKey(start), let endKey = exactTimeKey(end) {
                        require(
                            startKey.minute < endKey.minute || (startKey.minute == endKey.minute && startKey.second <= endKey.second),
                            "per-1",
                            "Observation.effectivePeriod",
                            "The end must be at or after the start"
                        )
                    } else {
                        pending("profile.period-precision", "Observation.effectivePeriod")
                    }
                }
            }
        default: fail("profile.effective-choice", "Observation.effective[x]", "A dateTime or Period is required")
        }
        if let issued = observation.issued { validateTimestamp(issued.value?.description, location: "Observation.issued") }
    }
    /// Compare UTC whole minutes and exact decimal seconds separately. Never convert source timestamps to binary64.
    private func exactTimeKey(_ value: DateTime) -> (minute: Int64, second: Decimal)? {
        guard let month = value.date.month, let day = value.date.day, let time = value.time, let zone = value.timeZone else {
            return nil
        }
        guard time.second < 60 else {
            return nil
        }
        let fraction = value.description.drop(while: { $0 != "." }).dropFirst().prefix(while: { $0.isNumber })
        guard fraction.count <= 30 else {
            return nil
        }
        let days = ExchangeInstant.days(fromYear: Int64(value.date.year), month: Int64(month), day: Int64(day))
        let utcMinute = days * 1_440 + Int64(time.hour) * 60 + Int64(time.minute) - Int64(zone.secondsFromGMT() / 60)
        return (utcMinute, time.second)
    }

    private mutating func validateTimestamp(_ text: String?, location: String) {
        guard let text else {
            pending("profile.time-primitive", location)
            return
        }
        require(text.contains("T"), "grove-mobile-effective-1", location, "A time of day is required")
        guard text.contains("T") else {
            return
        }
        let pattern =
            #"^[0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])T"#
            + #"([01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9](\.[0-9]+)?(Z|[+-](0[0-9]|1[0-3]):[0-5][0-9]|[+-]14:00)$"#
        guard text.range(of: pattern, options: .regularExpression) != nil else {
            pending("profile.time-lexical", location)
            return
        }
        let parts = text.prefix(10).split(separator: "-").compactMap { Int64($0) }
        guard parts.count == 3, parts[0] > 0 else {
            fail("profile.time-lexical", location, "Invalid Gregorian date")
            return
        }
        let date = ExchangeInstant.civilDate(fromDays: ExchangeInstant.days(fromYear: parts[0], month: parts[1], day: parts[2]))
        require(
            date.year == parts[0] && date.month == parts[1] && date.day == parts[2],
            "profile.time-lexical",
            location,
            "Invalid Gregorian date"
        )
    }

    func matches(_ coding: Coding, _ contract: CodingContract) -> Bool {
        coding.system?.value?.url.absoluteString == contract.system && coding.code?.value?.string == contract.code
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
