//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4
import Testing

@testable import GroveFHIRContract

struct ScalarObservationProfileValidationTests {
    enum Adapter: CaseIterable, Sendable {
        case mobile
        case healthKit
        case withings
    }

    struct Sample: Sendable {
        static let weight = Sample(
            measurement: "body-weight",
            codeSystem: "http://loinc.org",
            code: "29463-7",
            quantityCode: "kg",
            unit: "kg",
            healthKit: "HKQuantityTypeIdentifierBodyMass",
            withings: "withings/getmeas:1",
            value: "72.125"
        )
        static let oxygen = Sample(
            measurement: "oxygen-saturation",
            codeSystem: "http://loinc.org",
            code: "2708-6",
            quantityCode: "%",
            unit: "%",
            healthKit: "HKQuantityTypeIdentifierOxygenSaturation",
            withings: "withings/getmeas:54",
            value: "98.125"
        )
        static let steps = Sample(
            measurement: "step-count",
            codeSystem: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-mobile-measurement",
            code: "step-count-total",
            quantityCode: "{steps}",
            unit: "steps",
            healthKit: "HKQuantityTypeIdentifierStepCount",
            withings: "withings/getactivity:steps",
            value: "9007199254740993"
        )
        static let all = [weight, oxygen, steps]

        let measurement: String
        let codeSystem: String
        let code: String
        let quantityCode: String
        let unit: String
        let healthKit: String
        let withings: String
        let value: String

        var usesPeriod: Bool { measurement == "step-count" }

        func observation(adapter: Adapter = .mobile) -> String {
            let original: String
            switch adapter {
            case .mobile: original = WearableProfileValidatorTests.mobile
            case .healthKit: original = WearableProfileValidatorTests.healthKit
            case .withings: original = WearableProfileValidatorTests.withings
            }
            var text = original
                .replacingOccurrences(of: "grove-mobile-heart-rate", with: "grove-mobile-" + measurement)
                .replacingOccurrences(of: "http://loinc.org", with: codeSystem)
                .replacingOccurrences(of: "8867-4", with: code)
                .replacingOccurrences(of: "beats/minute", with: unit)
                .replacingOccurrences(of: "/min", with: quantityCode)
                .replacingOccurrences(of: #""value": 72,"#, with: "\"value\": \(value),")
                .replacingOccurrences(of: "HKQuantityTypeIdentifierHeartRate", with: healthKit)
                .replacingOccurrences(of: "withings/getmeas:11", with: withings)
            if usesPeriod {
                text = text
                    .replacingOccurrences(of: ScalarObservationProfileValidationTests.category, with: "")
                    .replacingOccurrences(
                        of: ScalarObservationProfileValidationTests.instant, with: ScalarObservationProfileValidationTests.period
                    )
            }
            return text
        }
    }

    private static let category = #""category": [{"coding": [{"system": "http://terminology.hl7.org/CodeSystem/observation-category", "code": "vital-signs"}]}],"#
    private static let instant = #""effectiveDateTime": "2026-08-19T10:30:00.251-07:00""#
    private static let period = #""effectivePeriod": {"start":"2026-08-19T10:30:00.251-07:00","end":"2026-08-19T10:30:01.251-07:00"}"#
    private static let healthKitValueSet = "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-source-type"
    private static let providerValueSet = "https://grovealliance.org/fhir/providers/ValueSet/provider-source-type"

    private func validate(_ text: String, requiredCodeSets: [String: Set<Data>] = [:]) -> ProfileValidationResult {
        WearableProfileValidator.validate(observationJSON: Data(text.utf8), requiredCodeSets: requiredCodeSets)
    }

    @Test(arguments: [WearableProfileValidatorTests.mobile, WearableProfileValidatorTests.healthKit, WearableProfileValidatorTests.withings])
    func acceptsLiteralUntypedHeartRateIdentifier(_ observation: String) throws {
        let verdict = try reviseIdentifiers(in: observation) { identifiers in
            identifiers.append(["system": "https://example.org/external", "value": "external-1"])
        }
        #expect(verdict.outcome == .valid, "\(verdict.diagnostics)")
    }

    @Test(arguments: ["primitive-companion", "relative-system", "duplicate-untyped", "duplicate-typed"])
    func unsupportedOrDuplicateUntypedHeartRateIdentifiers(variant: String) throws {
        let verdict = try reviseIdentifiers(in: WearableProfileValidatorTests.mobile) { identifiers in
            var literal: [String: Any] = ["system": "https://example.org/external", "value": "external-1"]
            switch variant {
            case "primitive-companion": literal["_value"] = ["id": "metadata"]
            case "relative-system": literal["system"] = "relative"
            case "duplicate-untyped": identifiers.append(literal)
            default: literal = identifiers[0].filter { $0.key != "type" }
            }
            identifiers.append(literal)
        }
        if variant.hasPrefix("duplicate") {
            #expect(verdict.outcome == .invalid)
            #expect(verdict.diagnostics.contains { $0.code == "grove-identifier-token-1" })
        } else {
            #expect(verdict.outcome == .indeterminate)
            #expect(verdict.diagnostics.contains { $0.code == "profile.identifier-type-coverage" })
        }
    }

    @Test(arguments: [0, 1])
    func untypedIdentifierCannotReplaceEitherMandatoryRole(index: Int) throws {
        let verdict = try reviseIdentifiers(in: WearableProfileValidatorTests.mobile) { identifiers in
            identifiers[index].removeValue(forKey: "type")
        }
        #expect(verdict.outcome == .invalid)
        #expect(verdict.diagnostics.contains { $0.code == "profile.identifier-slices" })
    }

    private func reviseIdentifiers(
        in observation: String, update: (inout [[String: Any]]) -> Void
    ) throws -> ProfileValidationResult {
        var resource = try #require(try JSONSerialization.jsonObject(with: Data(observation.utf8)) as? [String: Any])
        var identifiers = try #require(resource["identifier"] as? [[String: Any]])
        update(&identifiers)
        resource["identifier"] = identifiers
        return WearableProfileValidator.validate(observationJSON: try JSONSerialization.data(withJSONObject: resource))
    }

    @Test(arguments: Sample.all, Adapter.allCases)
    func acceptsOrdinaryScalarMappings(sample: Sample, adapter: Adapter) {
        let result = validate(sample.observation(adapter: adapter))
        #expect(result.outcome == .valid, "\(result.diagnostics)")
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test(arguments: Sample.all, Adapter.allCases)
    func rejectsWrongPrimaryCodeAndQuantity(sample: Sample, adapter: Adapter) {
        let text = sample.observation(adapter: adapter)
        for (original, replacement, diagnostic) in [
            ("\"code\": \"\(sample.code)\"", #""code": "foreign""#, "profile.measurement-code"),
            ("\"code\": \"\(sample.quantityCode)\"", #""code": "m""#, "profile.quantity-unit"),
            ("http://unitsofmeasure.org", "https://example.org/unit", "profile.quantity-unit"),
            ("\"value\": \(sample.value)", "\"value\": \(sample.value), \"comparator\": \"<\"", "profile.quantity-comparator")
        ] {
            let result = validate(text.replacingOccurrences(of: original, with: replacement))
            #expect(result.outcome == .invalid, "\(result.diagnostics)")
            #expect(result.diagnostics.contains { $0.code == diagnostic })
        }
    }

    @Test(arguments: Sample.all)
    func enforcesMeasurementChoicesAndCategory(sample: Sample) {
        let text = sample.observation()
        let wrong = text.replacingOccurrences(
            of: sample.usesPeriod ? Self.period : Self.instant,
            with: sample.usesPeriod ? Self.instant : Self.period
        )
        let wrongEffective = validate(wrong)
        #expect(wrongEffective.outcome == .invalid)
        #expect(wrongEffective.diagnostics.contains { $0.code == "profile.effective-choice" })

        let withoutUnit = validate(text.replacingOccurrences(of: "\"unit\": \"\(sample.unit)\", ", with: ""))
        if sample.usesPeriod {
            #expect(withoutUnit.outcome == .valid, "\(withoutUnit.diagnostics)")
            let extra = validate(text.replacingOccurrences(of: #""status": "final","#, with: #""status":"final","# + Self.category))
            #expect(extra.outcome == .indeterminate)
            #expect(extra.diagnostics.contains { $0.code == "profile.category-coverage" })
        } else {
            #expect(withoutUnit.outcome == .invalid)
            let noCategory = validate(text.replacingOccurrences(of: Self.category, with: ""))
            #expect(noCategory.outcome == .invalid)
            #expect(noCategory.diagnostics.contains { $0.code == "profile.vital-sign-category" })
            let wrongCategory = validate(text.replacingOccurrences(of: "vital-signs", with: "activity"))
            #expect(wrongCategory.outcome == .invalid)
            #expect(wrongCategory.diagnostics.contains { $0.code == "profile.vital-sign-category" })
        }
    }

    @Test
    func exactNumericDomains() {
        for sample in [Sample.oxygen, .steps] {
            let values = sample.usesPeriod ? ["0", "9007199254740993", "9007199254740994.0"] : ["0", "100", "99.9999999999999999"]
            for value in values {
                let result = validate(sample.observation().replacingOccurrences(of: "\"value\": \(sample.value)", with: "\"value\": \(value)"))
                #expect(result.outcome == .valid, "\(result.diagnostics)")
            }
            let invalid = sample.usesPeriod
                ? ["-1", "0.0000000000000001", "9007199254740993.25"] : ["-0.0000000000000001", "100.0000000000000001"]
            for value in invalid {
                let result = validate(sample.observation().replacingOccurrences(of: "\"value\": \(sample.value)", with: "\"value\": \(value)"))
                #expect(result.outcome == .invalid, "\(result.diagnostics)")
                #expect(result.diagnostics.contains { $0.code == "profile.quantity-domain" })
            }
        }
        let overprecision = Sample.oxygen.observation().replacingOccurrences(
            of: "\"value\": \(Sample.oxygen.value)", with: #""value": 100.000000000000000000000000000000000000001"#
        )
        #expect(validate(overprecision).outcome != .valid)
        // Weight's audited snapshot and catalog do not establish a minimum or maximum value.
        let negativeWeight = Sample.weight.observation().replacingOccurrences(of: "\"value\": \(Sample.weight.value)", with: #""value": -1"#)
        #expect(validate(negativeWeight).outcome == .valid)
    }

    @Test
    func stepPeriodAndDirectResultAreRequired() {
        let sample = Sample.steps
        let text = sample.observation()
        let missingEnd = text.replacingOccurrences(of: #","end":"2026-08-19T10:30:01.251-07:00""#, with: "")
        let missing = validate(missingEnd)
        #expect(missing.outcome == .invalid)
        #expect(missing.diagnostics.contains { $0.code == "profile.period-end" })
        let missingStart = validate(text.replacingOccurrences(of: #""start":"2026-08-19T10:30:00.251-07:00","#, with: ""))
        #expect(missingStart.outcome == .invalid)
        #expect(missingStart.diagnostics.contains { $0.code == "profile.period-start" })
        for end in ["2026-08-19T10:30:00.251-07:00", "2026-08-19T10:29:59.251-07:00"] {
            let result = validate(text.replacingOccurrences(of: "2026-08-19T10:30:01.251-07:00", with: end))
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "grove-step-count-period-1" })
        }
        let quantity = #""valueQuantity": {"value": 9007199254740993, "unit": "steps", "system": "http://unitsofmeasure.org", "code": "{steps}"}"#
        let memberOnly = validate(text.replacingOccurrences(of: quantity, with: #""hasMember":[{"reference":"Observation/other"}]"#))
        #expect(memberOnly.outcome == .invalid)
        #expect(memberOnly.diagnostics.contains { $0.code == "grove-step-count-result-1" })
        let absent = validate(text.replacingOccurrences(
            of: quantity,
            with: #""dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown"}]}"#
        ))
        #expect(absent.outcome == .valid, "\(absent.diagnostics)")
    }

    @Test(arguments: Sample.all)
    func crossMeasurementSourcesDeferEvenWithCompleteTerminology(sample: Sample) {
        let alternatives = Sample.all.filter { $0.measurement != sample.measurement }
        for (adapter, token, otherTokens, valueSet) in [
            (Adapter.healthKit, sample.healthKit, ["HKQuantityTypeIdentifierHeartRate"] + alternatives.map(\.healthKit), Self.healthKitValueSet),
            (Adapter.withings, sample.withings, ["withings/getmeas:11"] + alternatives.map(\.withings), Self.providerValueSet)
        ] {
            let text = sample.observation(adapter: adapter)
            let complete = [valueSet: Set(([token] + otherTokens).map { Data($0.utf8) })]
            #expect(validate(text, requiredCodeSets: complete).outcome == .valid)
            for other in otherTokens {
                let substituted = text.replacingOccurrences(of: token, with: other)
                #expect(validate(substituted).outcome == .indeterminate)
                let result = validate(substituted, requiredCodeSets: complete)
                #expect(result.outcome == .indeterminate)
                #expect(result.diagnostics.contains { $0.code == "profile.source-dispatch" })
                let rejected = validate(substituted, requiredCodeSets: [valueSet: [Data(token.utf8)]])
                #expect(rejected.outcome == .invalid)
                #expect(rejected.diagnostics.contains { $0.code == "profile.required-binding" })
            }
        }
    }

    @Test
    func knownNonHeartRateSourceDoesNotQualifyHeartRate() {
        for (text, token, other, valueSet) in [
            (WearableProfileValidatorTests.healthKit, "HKQuantityTypeIdentifierHeartRate", Sample.weight.healthKit, Self.healthKitValueSet),
            (WearableProfileValidatorTests.withings, "withings/getmeas:11", Sample.steps.withings, Self.providerValueSet)
        ] {
            let substituted = text.replacingOccurrences(of: token, with: other)
            let result = validate(substituted, requiredCodeSets: [valueSet: [Data(token.utf8), Data(other.utf8)]])
            #expect(result.outcome == .indeterminate)
            #expect(result.diagnostics.contains { $0.code == "profile.source-dispatch" })
        }
    }
}

extension ScalarObservationProfileValidationTests {
    private static let motionCode = """
        {"coding":[{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key",
        "code":"HKMetadataKeyHeartRateMotionContext"}]}
        """

    private func addingComponents(_ components: String, to observation: String) -> String {
        observation.replacingOccurrences(of: #""status": "final","#, with: "\"component\":[\(components)],\"status\":\"final\",")
    }

    private func motionComponent(_ code: String) -> String {
        """
        {"code":\(Self.motionCode),"valueCodeableConcept":{"coding":[
        {"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-heart-rate-motion-context","code":"\(code)"}]}}
        """
    }

    @Test(arguments: Sample.all)
    func unsupportedClaimsAndAdditionalComponentsDefer(sample: Sample) {
        let mobile = sample.observation()
        let versioned = mobile.replacingOccurrences(of: "grove-mobile-" + sample.measurement, with: "grove-mobile-" + sample.measurement + "|0.10.0")
        #expect(validate(versioned).outcome == .indeterminate)
        let component = """
            {"code":{"coding":[{"system":"http://loinc.org","code":"8310-5"}]},
            "valueQuantity":{"value":36.5,"system":"http://unitsofmeasure.org","code":"Cel"}}
            """
        let result = validate(addingComponents(component, to: sample.observation(adapter: .healthKit)))
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.component-coverage" })
        #expect(!result.diagnostics.contains { $0.code == "healthkit-motion-context-1" || $0.code == "profile.motion-context-binding" })
    }

    @Test(arguments: Sample.all)
    func healthKitMotionContextRequiresActualHeartRateCoding(sample: Sample) {
        let observation = sample.observation(adapter: .healthKit)
        let validValue = validate(addingComponents(motionComponent("sedentary"), to: observation))
        #expect(validValue.outcome == .invalid)
        #expect(validValue.diagnostics.contains { $0.code == "healthkit-motion-context-1" })
        #expect(!validValue.diagnostics.contains { $0.code == "profile.motion-context-binding" || $0.code == "profile.component-coverage" })

        for code in ["other", "Sedentary"] {
            let invalidValue = validate(addingComponents(motionComponent(code), to: observation))
            #expect(invalidValue.outcome == .invalid)
            #expect(invalidValue.diagnostics.contains { $0.code == "healthkit-motion-context-1" })
            #expect(invalidValue.diagnostics.contains { $0.code == "profile.motion-context-binding" })
        }
    }

    @Test(arguments: Sample.all)
    func healthKitMotionContextSliceAppliesWhenBothMeasurementCodesAreCarried(sample: Sample) {
        let observation = sample.observation(adapter: .healthKit)
        let mixedCodes = observation.replacingOccurrences(
            of: "\"code\": \"\(sample.code)\"}]",
            with: "\"code\": \"\(sample.code)\"}, {\"system\": \"http://loinc.org\", \"code\": \"8867-4\"}]"
        )
        #expect(mixedCodes != observation)
        let wrongSystem = mixedCodes.replacingOccurrences(
            of: #""system": "http://loinc.org", "code": "8867-4""#,
            with: #""system": "urn:iso:std:iso:11073:10101", "code": "8867-4""#
        )
        let wrongSystemResult = validate(addingComponents(motionComponent("sedentary"), to: wrongSystem))
        #expect(wrongSystemResult.outcome == .invalid)
        #expect(wrongSystemResult.diagnostics.contains { $0.code == "healthkit-motion-context-1" })
        #expect(!wrongSystemResult.diagnostics.contains { $0.code == "profile.motion-context-binding" })

        for code in ["not-set", "sedentary", "active"] {
            let allowed = validate(addingComponents(motionComponent(code), to: mixedCodes))
            #expect(allowed.outcome == .indeterminate)
            #expect(allowed.diagnostics.contains { $0.code == "profile.additional-terminology" })
            #expect(!allowed.diagnostics.contains { $0.code == "healthkit-motion-context-1" })
            #expect(!allowed.diagnostics.contains { $0.code == "profile.motion-context-binding" || $0.code == "profile.component-coverage" })
        }
        let wrongCode = validate(addingComponents(motionComponent("other"), to: mixedCodes))
        #expect(wrongCode.outcome == .invalid)
        #expect(wrongCode.diagnostics.contains { $0.code == "profile.motion-context-binding" })
        #expect(!wrongCode.diagnostics.contains { $0.code == "healthkit-motion-context-1" })

        let duplicate = validate(addingComponents(motionComponent("sedentary") + "," + motionComponent("active"), to: mixedCodes))
        #expect(duplicate.outcome == .invalid)
        #expect(duplicate.diagnostics.contains { $0.code == "profile.motion-context" })
        let wrongChoice = validate(addingComponents("{\"code\":\(Self.motionCode),\"valueString\":\"sedentary\"}", to: mixedCodes))
        #expect(wrongChoice.outcome == .invalid)
        #expect(wrongChoice.diagnostics.contains { $0.code == "profile.motion-context" })

        let absent = """
            {"code":\(Self.motionCode),"dataAbsentReason":{"coding":[
            {"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown"}]}}
            """
        let noValue = validate(addingComponents(absent, to: mixedCodes))
        #expect(noValue.outcome == .invalid)
        #expect(noValue.diagnostics.contains { $0.code == "profile.motion-context" && $0.location.hasSuffix(".value[x]") })
        #expect(noValue.diagnostics.contains { $0.code == "profile.motion-context" && $0.location == "Observation.component[0]" })
    }

    @Test
    func canonicallyEquivalentMotionMetadataCodeDoesNotQualify() {
        let correct = motionComponent("sedentary")
        let observation = WearableProfileValidatorTests.healthKit
        #expect(validate(addingComponents(correct, to: observation)).outcome == .valid)

        let alias = "H\u{212A}MetadataKeyHeartRateMotionContext"
        let aliasCoding = """
            {"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key","code":"\(alias)"}
            """
        let mixed = correct.replacingOccurrences(
            of: #""code":"HKMetadataKeyHeartRateMotionContext"}]"#,
            with: #""code":"HKMetadataKeyHeartRateMotionContext"},"# + aliasCoding + "]"
        )
        #expect(mixed != correct)
        let result = validate(addingComponents(mixed, to: observation))
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains {
            $0.code == "profile.additional-terminology" && $0.location.hasSuffix(".code.coding[1]")
        })
        let aliasOnly = correct.replacingOccurrences(of: "HKMetadataKeyHeartRateMotionContext", with: alias)
        let only = validate(addingComponents(aliasOnly, to: observation))
        #expect(only.outcome == .indeterminate)
        #expect(only.diagnostics.contains { $0.code == "profile.component-coverage" })
    }

    @Test
    func mixedMotionValueCodingsUseTheClosedExactCodeSystem() {
        let correct = motionComponent("sedentary")
        for invalid in ["other", "Sedentary"] {
            let coding = """
                {"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-heart-rate-motion-context","code":"\(invalid)"}
                """
            let mixed = correct.replacingOccurrences(of: #""code":"sedentary"}]"#, with: #""code":"sedentary"},"# + coding + "]")
            let result = validate(addingComponents(mixed, to: WearableProfileValidatorTests.healthKit))
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "profile.motion-context-binding" })
        }
        let foreign = #"{"system":"https://example.org/other","code":"sedentary"}"#
        let mixed = correct.replacingOccurrences(of: #""code":"sedentary"}]"#, with: #""code":"sedentary"},"# + foreign + "]")
        let result = validate(addingComponents(mixed, to: WearableProfileValidatorTests.healthKit))
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.additional-terminology" })
    }

    @Test(arguments: [
        ("manual-entry", "Manual entry"),
        ("actively-recorded", "Actively recorded"),
        ("automatically-recorded", "Automatically recorded")
    ])
    func generatedRecordingMethodDisplays(code: String, display: String) {
        let extensionJSON = """
            "extension":[{"url":"https://grovealliance.org/fhir/mobile/StructureDefinition/grove-recording-method",
            "valueCoding":{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-recording-method",
            "code":"\(code)","display":"\(display)"}}],
            """
        let text = Sample.oxygen.observation().replacingOccurrences(of: #""status": "final","#, with: extensionJSON + #""status": "final","#)
        let result = validate(text)
        #expect(result.outcome == .valid, "\(result.diagnostics)")
        #expect(validate(text.replacingOccurrences(of: display, with: "Other display")).outcome == .indeterminate)
        #expect(validate(text.replacingOccurrences(of: code, with: "UNKNOWN")).outcome == .invalid)
    }

    @Test(arguments: Sample.all)
    func graphRemainsIndeterminateForSupportingProfiles(sample: Sample) throws {
        let assembler = try ExchangeRecordFixtures.assembler()
        var observation = try JSONDecoder().decode(Observation.self, from: Data(sample.observation().utf8))
        observation.identifier = nil
        observation.subject = nil
        observation.id = nil
        let draft = ExchangeRecordDraft(
            instant: ExchangeRecordFixtures.instant,
            sourceRecord: try assembler.envelope.scope.sourceRecord(sourceType: sample.measurement, nativeRecordID: "record-1"),
            outputs: [ExchangeOutputDraft(role: "primary", resource: .observation(observation))]
        )
        let record = try assembler.assemble(draft).record
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let result = WearableProfileValidator.validate(graph: graph)
        #expect(result.outcome == .indeterminate)
        WearableGraphReferenceTests.expectSupportingDeferrals(result)
        #expect(graph.json == record.json)
    }
}
