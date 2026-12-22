//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct WearableProfileValidatorTests {
    // The required fields and identifier pairs from the Mobile profile-invariants control.
    static let mobile = """
        {
          "resourceType": "Observation",
          "id": "control",
          "meta": {"profile": ["https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate"]},
          "identifier": [ {
              "type": {"coding": [{"system": "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role", "code": "source-record"}]},
              "system": "https://study.example.org/fhir/NamingSystem/grove-source-record-v0/test-key/1",
              "value": "v0:test-key:1:ptHr751zWyYfaR2WIvrP1TfnVEK4bInC__ibP_AYfVY"
            }, {
              "type": {"coding": [{"system": "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role", "code": "source-output"}]},
              "system": "https://study.example.org/fhir/NamingSystem/grove-source-output-v0/test-key/1",
              "value": "v0:test-key:1:PPULnf0LKpASjIj8mU5TKafPKig_oqWND3_dHFShGd8"
            }
          ],
          "status": "final",
          "category": [{"coding": [{"system": "http://terminology.hl7.org/CodeSystem/observation-category", "code": "vital-signs"}]}],
          "code": {"coding": [{"system": "http://loinc.org", "code": "8867-4"}]},
          "subject": {"type": "Patient", "identifier": {"system": "https://study.example.org/participant", "value": "participant-001"}},
          "effectiveDateTime": "2026-08-19T10:30:00.251-07:00",
          "valueQuantity": {"value": 72, "unit": "beats/minute", "system": "http://unitsofmeasure.org", "code": "/min"}
        }
        """
    static let healthKit = provider(
        "healthkit",
        extensionJSON: """
            {"url": "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-source-type", "valueCode": "HKQuantityTypeIdentifierHeartRate"}
            """
    )
    static let withings = provider(
        "withings",
        extensionJSON: """
            {"url": "https://grovealliance.org/fhir/providers/StructureDefinition/provider", "valueCode": "withings"},
            {"url": "https://grovealliance.org/fhir/providers/StructureDefinition/provider-source-type", "valueCode": "withings/getmeas:11"}
            """
    )
    private static func provider(_ name: String, extensionJSON: String) -> String {
        mobile.replacingOccurrences(
            of: "grove-mobile-heart-rate\"]",
            with: "grove-mobile-heart-rate\", \"https://grovealliance.org/fhir/\(name)/StructureDefinition/\(name)-observation\"]"
        )
        .replacingOccurrences(of: #""status": "final","#, with: "\"extension\": [\(extensionJSON)], \"status\": \"final\",")
    }

    private func validate(_ text: String) -> ProfileValidationResult { WearableProfileValidator.validate(observationJSON: Data(text.utf8)) }
    @Test
    func acceptsCoveredScalarFamilies() {
        for text in [Self.mobile, Self.healthKit, Self.withings] {
            let result = validate(text)
            #expect(result.outcome == .valid, "\(result.diagnostics)")
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }
    @Test(arguments: [
        ("control-1.a", true), (String(repeating: "a", count: 64), true),
        ("control\n", false), ("control/1", false), ("contról", false), (String(repeating: "a", count: 65), false)
    ])
    func resourceIDUsesExactR4Grammar(value: String, valid: Bool) throws {
        var root = try #require(JSONSerialization.jsonObject(with: Data(Self.mobile.utf8)) as? [String: Any])
        root["id"] = value
        let result = WearableProfileValidator.validate(observationJSON: try JSONSerialization.data(withJSONObject: root))
        #expect(result.outcome == (valid ? .valid : .invalid), "\(result.diagnostics)")
        #expect(result.diagnostics.contains { $0.code == "profile.id" && $0.location == "Observation.id" } == !valid)
    }

    @Test
    func heartRateUsesTheSharedContainmentRules() throws {
        let cases = [
            (#"[{"resourceType":"Patient","id":"inner","contained":[{"resourceType":"Patient","id":"nested"}]}]"#, 620),
            (#"[{"resourceType":"Patient","id":"inner","meta":{"versionId":"1"}}]"#, 622),
            (#"[{"resourceType":"Patient","id":"inner","meta":{"security":[{"code":"restricted"}]}}]"#, 623)
        ]
        for original in [Self.mobile, Self.healthKit, Self.withings] {
            for (contained, rule) in cases {
                let text = original.replacingOccurrences(
                    of: #""status": "final","#, with: #""status":"final","contained":\#(contained),"#
                )
                let result = validate(text)
                #expect(result.outcome == .invalid)
                #expect(result.diagnostics.contains {
                    $0.code == "profile.generated-inherited" && $0.location == "Observation"
                        && $0.reason.contains("rule \(rule) failed")
                })
            }
            #expect(validate(original).outcome == .valid)
        }
        #expect(!WearableProfileValidator.admissionQualified)
        let unsupported = Self.mobile.replacingOccurrences(
            of: #""status": "final","#, with: #""status":"final","contained":[{"resourceType":"Patient","_resourceType":{}}],"#
        )
        #expect(!validate(unsupported).diagnostics.contains { $0.code == "profile.generated-inherited" && $0.location == "Observation" })
    }

    @Test
    func heartRateUsesCategoryPatternAndFixedCoding() throws {
        for original in [Self.mobile, Self.healthKit, Self.withings] {
            let system = "http://terminology.hl7.org/CodeSystem/observation-category"
            let vital = ["system": system, "code": "vital-signs"]
            let other = ["system": system, "code": "activity"]
            let unspecified = ["system": system, "code": "exam"]
            let alternateSystem = ["system": "https://example.org/fhir/CodeSystem/category", "code": "vital-signs"]
            var root = try #require(JSONSerialization.jsonObject(with: Data(original.utf8)) as? [String: Any])

            struct CategoryCase {
                let categories: [[String: Any]]
                let code: String
                let location: String
            }
            let cases = [
                CategoryCase(
                    categories: [["coding": [vital]], ["coding": [other]]],
                    code: "profile.heart-rate-category-pattern",
                    location: "Observation.category[1]"
                ),
                CategoryCase(
                    categories: [["coding": [vital, other]]],
                    code: "profile.vital-sign-category-fixed-coding",
                    location: "Observation.category[0].coding[1].code"
                ),
                CategoryCase(
                    categories: [["coding": [vital]], ["coding": [other, unspecified]]],
                    code: "profile.heart-rate-category-pattern",
                    location: "Observation.category[1]"
                ),
                CategoryCase(
                    categories: [["coding": [vital, alternateSystem]]],
                    code: "profile.vital-sign-category-fixed-coding",
                    location: "Observation.category[0].coding[1].system"
                )
            ]
            for fixture in cases {
                root["category"] = fixture.categories
                let result = WearableProfileValidator.validate(observationJSON: try JSONSerialization.data(withJSONObject: root))
                #expect(result.outcome == .invalid)
                #expect(result.diagnostics.contains { $0.code == fixture.code && $0.location == fixture.location })
            }

            root["implicitRules"] = "https://example.org/fhir/implicit"
            root["category"] = cases[0].categories
            let modifier = WearableProfileValidator.validate(observationJSON: try JSONSerialization.data(withJSONObject: root))
            #expect(modifier.outcome == .indeterminate)
            #expect(!modifier.diagnostics.contains { $0.code == cases[0].code })
            root.removeValue(forKey: "implicitRules")

            var extended: [String: Any] = other
            extended["_code"] = ["extension": [["url": "https://example.org/fhir/extension", "valueString": "evidence"]]]
            root["category"] = [["coding": [vital, extended]]]
            let companion = WearableProfileValidator.validate(observationJSON: try JSONSerialization.data(withJSONObject: root))
            #expect(companion.outcome == .indeterminate)
            #expect(!companion.diagnostics.contains { $0.code == cases[1].code })
        }
    }

    @Test(arguments: [
        ("8867-4", "1234-5", "profile.heart-rate-code"), ("vital-signs", "activity", "profile.vital-sign-category"),
        ("/min", "kg", "profile.quantity-unit"), ("\"unit\": \"beats/minute\", ", "", "profile.quantity-required"),
        ("\"value\": 72", "\"value\": 72, \"comparator\": \"<\"", "profile.quantity-comparator"),
        ("2026-08-19T10:30:00.251-07:00", "2026-08-19", "grove-mobile-effective-1"),
        ("source-output", "source-record", "profile.identifier-slices")
    ]) func rejectsMissingAndFixedConstraints(original: String, replacement: String, code: String) {
        let result = validate(Self.mobile.replacingOccurrences(of: original, with: replacement))
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == code })
    }
    @Test
    func rejectsForbiddenAdapterIssuedAndWrongProvider() {
        for text in [Self.healthKit, Self.withings] {
            let result = validate(
                text.replacingOccurrences(of: #""status": "final","#, with: #""issued":"2026-08-19T17:30:00Z", "status": "final","#)
            )
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "profile.adapter-issued" })
        }
        let wrong = validate(Self.withings.replacingOccurrences(of: #""valueCode": "withings""#, with: #""valueCode": "oura""#))
        #expect(wrong.outcome == .invalid)
        #expect(wrong.diagnostics.contains { $0.code == "profile.extension-value" })
    }
    @Test
    func healthKitRequiresItsSourceAndConstrainsMotionContext() {
        let source =
            #""extension": [{"url": "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-source-type", "#
            + #""valueCode": "HKQuantityTypeIdentifierHeartRate"}],"#
        let component = """
            {"code":{"coding":[{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key","code":"HKMetadataKeyHeartRateMotionContext"}]},
             "valueCodeableConcept":{"coding":[{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-heart-rate-motion-context","code":"sedentary"}]}}
            """
        let withMotion = Self.healthKit.replacingOccurrences(
            of: #""status": "final","#,
            with: "\"component\": [\(component)], \"status\": \"final\","
        )
        let motionResult = validate(withMotion)
        #expect(motionResult.outcome == .valid, "\(motionResult.diagnostics)")
        let wrong = validate(withMotion.replacingOccurrences(of: "sedentary", with: "other"))
        #expect(wrong.outcome == .invalid)
        #expect(wrong.diagnostics.contains { $0.code == "profile.motion-context-binding" })
        let duplicated = validate(withMotion.replacingOccurrences(of: component, with: component + "," + component))
        #expect(duplicated.outcome == .invalid)
        #expect(duplicated.diagnostics.contains { $0.code == "profile.motion-context" })
        let missing = validate(Self.healthKit.replacingOccurrences(of: source, with: ""))
        #expect(missing.outcome == .invalid)
        #expect(missing.diagnostics.contains { $0.code == "profile.required-extension" })
    }

    @Test
    func sourcePrecisionAndPeriodOrder() {
        let withings = Self.withings.replacingOccurrences(
            of: #""effectiveDateTime": "2026-08-19T10:30:00.251-07:00""#,
            with: #""effectivePeriod": {"start":"2026-08-19T10:30:00.251123-07:00","end":"2026-08-19T17:30:00.251124Z"}"#
        )
        let bytes = Data(withings.utf8)
        let result = WearableProfileValidator.validate(observationJSON: bytes)
        #expect(result.outcome == .valid, "\(result.diagnostics)")
        let backwards = validate(withings.replacingOccurrences(of: "251124Z", with: "251122Z"))
        #expect(backwards.outcome == .invalid)
        #expect(backwards.diagnostics.contains { $0.code == "per-1" })
    }
    @Test
    func requiredBindingAndUnsupportedFeatures() {
        let unknown = Self.healthKit.replacingOccurrences(of: "HKQuantityTypeIdentifierHeartRate", with: "other")
        let generated = validate(unknown)
        #expect(generated.outcome == .invalid, "\(generated.diagnostics)")
        #expect(generated.diagnostics.contains {
            $0.code == "profile.generated-binding" && $0.reason.contains("rule 14823 failed")
                && $0.location.hasSuffix(".valueCode")
        })
        // Complete terminology proves membership, not compatibility with the selected measurement.
        let bodyMass = Self.healthKit.replacingOccurrences(of: "HKQuantityTypeIdentifierHeartRate", with: "HKQuantityTypeIdentifierBodyMass")
        let unsupported = validate(bodyMass)
        #expect(unsupported.outcome == .indeterminate, "\(unsupported.diagnostics)")
        #expect(unsupported.diagnostics.contains { $0.code == "profile.required-terminology" })
        #expect(!unsupported.diagnostics.contains { $0.reason.contains("rule 14823 failed") })
        let withEvidence = WearableProfileValidator.validate(
            observationJSON: Data(unknown.utf8),
            requiredCodeSets: [
                "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-source-type": [Data("HKQuantityTypeIdentifierHeartRate".utf8)]
            ]
        )
        #expect(withEvidence.outcome == .invalid)
        #expect(withEvidence.diagnostics.contains { $0.code == "profile.required-binding" })
        let bodySite = Self.mobile.replacingOccurrences(
            of: #""status": "final","#,
            with: #""status": "final", "bodySite": {"coding":[{"system":"http://snomed.info/sct","code":"1234"}]},"#
        )
        #expect(validate(bodySite).outcome == .indeterminate)
        let versioned = Self.mobile.replacingOccurrences(of: "grove-mobile-heart-rate", with: "grove-mobile-heart-rate|0.10.0")
        #expect(validate(versioned).outcome == .indeterminate)
    }
    @Test
    func requiredTerminologyUsesExactCodeBytes() {
        let code = "HKQuantityTypeIdentifierHeartRate"
        let alias = "HKQuantityTypeIdentifierHeartRate"
        let text = Self.healthKit.replacingOccurrences(of: code, with: alias)
        #expect(validate(text).outcome == .indeterminate)
        let valueSet = "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-source-type"
        let result = WearableProfileValidator.validate(
            observationJSON: Data(text.utf8), requiredCodeSets: [valueSet: [Data(code.utf8)]]
        )
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.required-binding" })
    }
    @Test
    func opaqueIdentifierRequiresCanonicalValue() {
        let malformed = Self.mobile.replacingOccurrences(of: "v0:test-key:1:ptHr751zWyYfaR2WIvrP1TfnVEK4bInC__ibP_AYfVY", with: "x")
        let result = validate(malformed)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "grove-opaque-identifier-value-1" })
    }
    @Test
    func graphJSONLimitAndModelFailuresDefer() {
        let nested = String(repeating: "[", count: 520) + "0" + String(repeating: "]", count: 520)
        let result = WearableProfileValidator.validate(graphJSON: Data(nested.utf8), kind: .active)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.json-limit" })
        #expect(WearableProfileValidator.validate(graphJSON: Data("{".utf8), kind: .active).outcome == .invalid)
    }
    @Test
    func graphPolicyFailuresRemainInvalid() throws {
        let record = try ExchangeRecordFixtures.record()
        let bytes = String(decoding: record.json, as: UTF8.self)
        let missingType = Data(bytes.replacingOccurrences(of: #""resourceType":"Observation""#, with: #""ignoredResourceType":"Observation""#).utf8)
        #expect(throws: ExchangeGraphError.invalidEntries("Bundle entry has no resourceType")) {
            try ExchangeGraph(validating: missingType, kind: .active)
        }
        #expect(WearableProfileValidator.validate(graphJSON: missingType, kind: .active).outcome == .invalid)
        let original = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-conversion-provenance"
        let adapter = "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-conversion-provenance"
        let extra = Data(bytes.replacingOccurrences(of: original, with: adapter + "\",\"" + original).utf8)
        #expect(throws: ExchangeGraphError.invalidEntries("An adapter conversion Provenance claims more than its adapter's profile")) {
            try ExchangeGraph(validating: extra, kind: .active)
        }
        #expect(WearableProfileValidator.validate(graphJSON: extra, kind: .active).outcome == .invalid)
    }
    @Test
    func graphModelRetentionFailureRequiresFallback() throws {
        let record = try ExchangeRecordFixtures.record()
        let bytes = String(decoding: record.json, as: UTF8.self)
        let unretained = Data(bytes.replacingOccurrences(of: #""resourceType":"Bundle""#, with: #""resourceType":"Bundle","unmodeled":true"#).utf8)
        #expect(throws: ExchangeGraphError.invalidEntries("Serialized Bundle carries content the model does not keep")) {
            try ExchangeGraph(validating: unretained, kind: .active)
        }
        let result = WearableProfileValidator.validate(graphJSON: unretained, kind: .active)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.graph-model-decode" })
    }
    @Test
    func dataAbsentReasonCanReplaceQuantity() {
        let absent = Self.mobile.replacingOccurrences(
            of: #""valueQuantity": {"value": 72, "unit": "beats/minute", "system": "http://unitsofmeasure.org", "code": "/min"}"#,
            with:
                #""dataAbsentReason": {"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"asked-unknown"}]}"#
        )
        #expect(validate(absent).outcome == .valid)
        let foreign = absent.replacingOccurrences(of: "asked-unknown", with: "unknown-code")
        #expect(validate(foreign).outcome == .invalid)
    }
    @Test
    func existingGraphPolicyDoesNotProveImposedHeartRateCategory() throws {
        let record = try ExchangeRecordFixtures.record()
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let result = WearableProfileValidator.validate(graph: graph)
        #expect(graph.json == record.json)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.vital-sign-category" && $0.location.hasPrefix("Bundle.entry[") })
    }

    @Test
    func strictJSONRefusesDuplicates() {
        let text = Self.mobile.replacingOccurrences(of: #""status": "final","#, with: #""status": "unknown", "status": "final","#)
        #expect(validate(text).outcome == .invalid)
    }
}

extension WearableProfileValidatorTests {
    @Test
    func standaloneReferencesRequireTargets() {
        let fields = [
            #""device":{"reference":"Device/recording"},"#,
            #""extension":[{"url":"http://hl7.org/fhir/StructureDefinition/observation-gatewayDevice","valueReference":{"reference":"Device/application"}}],"#,
            #""extension":[{"url":"http://hl7.org/fhir/StructureDefinition/workflow-researchStudy","valueReference":{"reference":"ResearchStudy/study"}}],"#,
            #""device":{"type":"Device","identifier":{"system":"https://example.org/devices","value":"external"}},"#
        ]
        for field in fields {
            let text = Self.mobile.replacingOccurrences(of: #""status": "final","#, with: field + #""status": "final","#)
            let result = validate(text)
            #expect(result.outcome == .indeterminate)
            #expect(result.diagnostics.contains { $0.code == "profile.reference-target" })
        }
        let wrongType = Self.mobile.replacingOccurrences(
            of: #""status": "final","#,
            with: #""device":{"reference":"Patient/patient","type":"Patient"}, "status": "final","#
        )
        #expect(validate(wrongType).outcome == .invalid)
        let externalPatient = Self.mobile.replacingOccurrences(
            of: #""type": "Patient", "identifier": {"system": "https://study.example.org/participant", "value": "participant-001"}"#,
            with: #""reference": "Patient/participant-001""#
        )
        #expect(validate(externalPatient).outcome == .indeterminate)
    }

    @Test(arguments: [
        #"{"system":"https://example.org/external"}"#,
        #"{"value":"external"}"#,
        #"{"type":{"text":"External identifier"}}"#
    ])
    func standaloneExternalIdentifierComponentsAreOptional(identifier: String) {
        let fields = [
            "\"device\":{\"type\":\"Device\",\"identifier\":\(identifier)},",
            """
            "extension":[{"url":"http://hl7.org/fhir/StructureDefinition/observation-gatewayDevice",
            "valueReference":{"type":"Device","identifier":\(identifier)}}],
            """,
            """
            "extension":[{"url":"http://hl7.org/fhir/StructureDefinition/workflow-researchStudy",
            "valueReference":{"type":"ResearchStudy","identifier":\(identifier)}}],
            """
        ]
        for field in fields {
            let text = Self.mobile.replacingOccurrences(of: #""status": "final","#, with: field + #""status": "final","#)
            let result = validate(text)
            #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
            #expect(result.diagnostics.contains { $0.code == "profile.reference-target" })
            #expect(!result.diagnostics.contains { $0.code == "profile.identifier-required" })
        }
    }

    @Test
    func timezoneUsesPinnedExactBindingAndOffsetEvidence() {
        let extensionJSON = #"{"url":"http://hl7.org/fhir/StructureDefinition/timezone","valueCode":"America/Los_Angeles"}"#
        let metadata = "{\"extension\":[\(extensionJSON)]}"
        let text = Self.mobile.replacingOccurrences(of: #""status": "final","#, with: "\"_effectiveDateTime\":\(metadata), \"status\": \"final\",")
        #expect(validate(text).outcome == .valid)
        #expect(validate(text.replacingOccurrences(of: "America/Los_Angeles", with: "US/Pacific")).outcome == .valid)
        let evidence = ["http://hl7.org/fhir/ValueSet/timezones": Set([Data("America/Los_Angeles".utf8)])]
        func checked(_ input: String) -> ProfileValidationResult {
            WearableProfileValidator.validate(observationJSON: Data(input.utf8), requiredCodeSets: evidence)
        }
        #expect(checked(text).outcome == .valid)
        let wrongOffset = checked(text.replacingOccurrences(of: "251-07:00", with: "251-06:00"))
        #expect(wrongOffset.outcome == .invalid)
        #expect(wrongOffset.diagnostics.map(\.code) == ["profile.timezone-offset"])
        #expect(checked(text.replacingOccurrences(of: "America/Los_Angeles", with: "america/Los_Angeles")).outcome == .invalid)
        #expect(checked(text.replacingOccurrences(of: "valueCode", with: "valueString")).outcome == .invalid)
        #expect(checked(text.replacingOccurrences(of: extensionJSON, with: extensionJSON + "," + extensionJSON)).outcome == .invalid)
        let extra = text.replacingOccurrences(of: #""valueCode":"America/Los_Angeles""#, with: #""id":"extra","valueCode":"America/Los_Angeles""#)
        #expect(checked(extra).outcome == .indeterminate)
        let period = text.replacingOccurrences(
            of: #""effectiveDateTime": "2026-08-19T10:30:00.251-07:00""#,
            with: #""effectivePeriod":{"start":"2026-08-19T10:30:00.251-07:00","end":"2026-08-19T10:30:01.251-07:00","# +
                "\"_start\":\(metadata),\"_end\":\(metadata)}"
        )
        .replacingOccurrences(of: "\"_effectiveDateTime\":\(metadata), ", with: "")
        #expect(checked(period).outcome == .valid)
        for (input, endpoint) in [
            (period.replacingOccurrences(of: "10:30:00.251-07:00", with: "10:30:00.251-06:00"), "_start"),
            (period.replacingOccurrences(of: "10:30:01.251-07:00", with: "10:30:01.251-08:00"), "_end")
        ] {
            let result = checked(input)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.map(\.code) == ["profile.timezone-offset"])
            #expect(result.diagnostics.map(\.location) == ["Observation.effectivePeriod.\(endpoint).extension[0]"])
        }
    }

    @Test(arguments: [
        ("America/Los_Angeles", "2026-03-08T01:59:59.999999-08:00", true),
        ("America/Los_Angeles", "2026-03-08T02:30:00-08:00", false),
        ("America/Los_Angeles", "2026-11-01T01:30:00-07:00", true),
        ("America/Los_Angeles", "2026-11-01T01:30:00-08:00", true),
        ("Europe/Paris", "1911-03-10T23:50:38.999999Z", false),
        ("Europe/Paris", "1911-03-10T23:50:39Z", true),
        ("America/Los_Angeles", "2050-07-15T12:00:00-07:00", true)
    ])
    func timezoneUsesWrittenInstantAtBoundaries(zone: String, timestamp: String, valid: Bool) {
        let metadata = """
        {"extension":[{"url":"http://hl7.org/fhir/StructureDefinition/timezone","valueCode":"\(zone)"}]}
        """
        let input = Self.mobile
            .replacingOccurrences(of: #""status": "final","#, with: "\"_effectiveDateTime\":\(metadata), \"status\": \"final\",")
            .replacingOccurrences(of: "2026-08-19T10:30:00.251-07:00", with: timestamp)
        let result = validate(input)
        #expect(result.outcome == (valid ? .valid : .invalid), "\(result.diagnostics)")
        if !valid {
            #expect(result.diagnostics.contains { $0.code == "profile.timezone-offset" })
        }
    }

    @Test
    func writtenTemporalFloorAndUnsupportedRange() {
        let fraction = String(repeating: "9", count: 110)
        if case let .exact(instant) = WrittenFHIRInstant.parse("1969-12-31T23:59:59.\(fraction)Z") {
            #expect(instant.utcSecond == -1)
            #expect(instant.offsetMinutes == 0)
        } else {
            Issue.record("Expected exact written UTC second")
        }
        if case let .exact(instant) = WrittenFHIRInstant.parse("0001-01-01T00:00:00+14:00") {
            #expect(PinnedTimezoneRules.agreement(
                zone: "Pacific/Kiritimati", utcSecond: instant.utcSecond, writtenOffsetMinutes: instant.offsetMinutes
            ) == .indeterminate)
        } else {
            Issue.record("Expected exact written instant outside the supported UTC range")
        }
        guard case .unavailable = WrittenFHIRInstant.parse("2026-01-01T00:00:00Z\n"),
              case .unavailable = WrittenFHIRInstant.parse("2016-12-31T23:59:60Z"),
              case .invalidDate = WrittenFHIRInstant.parse("2026-02-30T00:00:00Z") else {
            Issue.record("Malformed or unsupported written timestamps must not establish offset evidence")
            return
        }
    }

    @Test
    func recordingMethodUsesPinnedDisplay() {
        let extensionJSON = """
            {"url":"https://grovealliance.org/fhir/mobile/StructureDefinition/grove-recording-method","valueCoding":{
            "system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-recording-method","code":"manual-entry","display":"Manual entry"}}
            """
        let text = Self.mobile.replacingOccurrences(of: #""status": "final","#, with: "\"extension\":[\(extensionJSON)], \"status\":\"final\",")
        let result = validate(text)
        #expect(result.outcome == .valid, "\(result.diagnostics)")
        #expect(validate(text.replacingOccurrences(of: "Manual entry", with: "Other display")).outcome == .indeterminate)
        #expect(validate(text.replacingOccurrences(of: "valueCoding", with: "valueCodeableConcept")).outcome != .valid)
    }
}
