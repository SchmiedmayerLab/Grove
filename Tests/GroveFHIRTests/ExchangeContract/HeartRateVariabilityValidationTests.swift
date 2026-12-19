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

struct HeartRateVariabilityValidationTests {
    struct Sample: Sendable {
        static let rmssd = Sample(
            statistic: "rmssd",
            system: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-mobile-measurement",
            code: "heart-rate-variability-rmssd",
            display: nil,
            healthKitSource: "HKQuantityTypeIdentifierHeartRateVariabilityRMSSD",
            value: "42"
        )
        static let sdnn = Sample(
            statistic: "sdnn",
            system: "http://loinc.org",
            code: "112429-6",
            display: "Heart rate variability SDNN [Time]",
            healthKitSource: "HKQuantityTypeIdentifierHeartRateVariabilitySDNN",
            value: "58"
        )
        static let all = [rmssd, sdnn]

        let statistic: String
        let system: String
        let code: String
        let display: String?
        let healthKitSource: String
        let value: String

        var measurement: String { "heart-rate-variability-" + statistic }
        var supportsPeriod: Bool { statistic == "rmssd" }
        var other: Sample { supportsPeriod ? Self.sdnn : Self.rmssd }
        var primaryCoding: String {
            let displayMember = display.map { ", \"display\": \"\($0)\"" } ?? ""
            return "{\"system\": \"\(system)\", \"code\": \"\(code)\"\(displayMember)}"
        }
        var quantity: String {
            "\"valueQuantity\": {\"value\": \(value), \"system\": \"http://unitsofmeasure.org\", \"code\": \"ms\"}"
        }

        func observation(from base: String = WearableProfileValidatorTests.mobile) -> String {
            base.replacingOccurrences(of: "grove-mobile-heart-rate", with: "grove-mobile-" + measurement)
                .replacingOccurrences(of: #""code": {"coding": [{"system": "http://loinc.org", "code": "8867-4"}]}"#, with: "\"code\": {\"coding\": [\(primaryCoding)]}")
                .replacingOccurrences(of: HeartRateVariabilityValidationTests.category, with: "")
                .replacingOccurrences(
                    of: #""valueQuantity": {"value": 72, "unit": "beats/minute", "system": "http://unitsofmeasure.org", "code": "/min"}"#,
                    with: quantity
                )
                .replacingOccurrences(of: "HKQuantityTypeIdentifierHeartRate", with: healthKitSource)
        }
    }

    private static let category = #""category": [{"coding": [{"system": "http://terminology.hl7.org/CodeSystem/observation-category", "code": "vital-signs"}]}],"#
    private static let instant = #""effectiveDateTime": "2026-08-19T10:30:00.251-07:00""#
    private static let period = #""effectivePeriod": {"start":"2026-08-19T10:30:00-07:00","end":"2026-08-19T10:31:00-07:00"}"#
    private static let healthKitValueSet = "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-source-type"

    private func validate(_ text: String, requiredCodeSets: [String: Set<Data>] = [:]) -> ProfileValidationResult {
        WearableProfileValidator.validate(observationJSON: Data(text.utf8), requiredCodeSets: requiredCodeSets)
    }

    @Test(arguments: Sample.all, [false, true])
    func mobileAndHealthKitHrvMappings(sample: Sample, healthKit: Bool) {
        let base = healthKit ? WearableProfileValidatorTests.healthKit : WearableProfileValidatorTests.mobile
        let text = sample.observation(from: base)
        let result = validate(text)
        #expect(result.outcome == .valid, "\(result.diagnostics)")
        // Optional unit text is carried by the producers; the normative code is still ms.
        let withUnit = text.replacingOccurrences(of: #""code": "ms""#, with: #""unit": "ms", "code": "ms""#)
        #expect(validate(withUnit).outcome == .valid)
        // Neither snapshot has a resolved numeric boundary or integral-only rule.
        let fractional = text.replacingOccurrences(of: "\"value\": \(sample.value)", with: #""value": 42.0000000000000001"#)
        let negative = text.replacingOccurrences(of: "\"value\": \(sample.value)", with: #""value": -1.25"#)
        #expect(validate(fractional).outcome == .valid)
        #expect(validate(negative).outcome == .valid)
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test(arguments: Sample.all, [false, true])
    func distinctCodesAndExactQuantityShape(sample: Sample, healthKit: Bool) {
        let base = healthKit ? WearableProfileValidatorTests.healthKit : WearableProfileValidatorTests.mobile
        let text = sample.observation(from: base)
        let wrongCode = validate(text.replacingOccurrences(of: sample.primaryCoding, with: sample.other.primaryCoding))
        #expect(wrongCode.outcome == .invalid)
        #expect(wrongCode.diagnostics.contains { $0.code == "profile.measurement-code" })
        let mixed = validate(text.replacingOccurrences(of: sample.primaryCoding, with: sample.primaryCoding + "," + sample.other.primaryCoding))
        #expect(mixed.outcome == .indeterminate)
        #expect(mixed.diagnostics.contains { $0.code == "profile.additional-terminology" })
        for (original, replacement, diagnostic) in [
            (#""code": "ms""#, #""code": "s""#, "profile.quantity-unit"),
            ("http://unitsofmeasure.org", "https://example.org/units", "profile.quantity-unit"),
            ("\"value\": \(sample.value), ", "", "profile.quantity-required"),
            ("\"value\": \(sample.value)", "\"value\": \(sample.value), \"comparator\": \"<\"", "profile.quantity-comparator"),
            (sample.quantity, #""valueString": "42""#, "profile.value-choice")
        ] {
            let result = validate(text.replacingOccurrences(of: original, with: replacement))
            #expect(result.outcome == .invalid, "\(result.diagnostics)")
            #expect(result.diagnostics.contains { $0.code == diagnostic })
        }
        let absent = validate(text.replacingOccurrences(
            of: sample.quantity,
            with: #""dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown"}]}"#
        ))
        #expect(absent.outcome == .valid)
    }

    @Test(arguments: [false, true])
    func rmssdPeriodChoiceAndEndpoints(healthKit: Bool) {
        let base = healthKit ? WearableProfileValidatorTests.healthKit : WearableProfileValidatorTests.mobile
        let rmssd = Sample.rmssd.observation(from: base).replacingOccurrences(of: Self.instant, with: Self.period)
        let closed = validate(rmssd)
        #expect(closed.outcome == .valid, "\(closed.diagnostics)")
        let openEnd = validate(rmssd.replacingOccurrences(of: #","end":"2026-08-19T10:31:00-07:00""#, with: ""))
        #expect(openEnd.outcome == .valid, "\(openEnd.diagnostics)")
        // There is no strict-end-after-start rule for RMSSD.
        let same = validate(rmssd.replacingOccurrences(of: "10:31:00-07:00", with: "10:30:00-07:00"))
        #expect(same.outcome == .valid)
        let reversed = validate(rmssd.replacingOccurrences(of: "10:31:00-07:00", with: "10:29:00-07:00"))
        #expect(reversed.outcome == .invalid)
        #expect(reversed.diagnostics.contains { $0.code == "per-1" })
        let missingStart = validate(rmssd.replacingOccurrences(of: #""start":"2026-08-19T10:30:00-07:00","#, with: ""))
        #expect(missingStart.outcome == .invalid)
        #expect(missingStart.diagnostics.contains { $0.code == "profile.period-start" })

        let sdnn = validate(Sample.sdnn.observation(from: base).replacingOccurrences(of: Self.instant, with: Self.period))
        #expect(sdnn.outcome == .invalid)
        #expect(sdnn.diagnostics.contains { $0.code == "profile.effective-choice" })
    }

    @Test(arguments: Sample.all)
    func exactSourceCompatibilityAndUnsupportedClaims(sample: Sample) {
        let text = sample.observation(from: WearableProfileValidatorTests.healthKit)
        let complete = [Self.healthKitValueSet: Set([Data(Sample.rmssd.healthKitSource.utf8), Data(Sample.sdnn.healthKitSource.utf8)])]
        #expect(validate(text, requiredCodeSets: complete).outcome == .valid)

        let swapped = text.replacingOccurrences(of: sample.healthKitSource, with: sample.other.healthKitSource)
        #expect(validate(swapped).outcome == .indeterminate)
        let member = validate(swapped, requiredCodeSets: complete)
        #expect(member.outcome == .indeterminate)
        #expect(member.diagnostics.contains { $0.code == "profile.source-dispatch" })
        let excluded = validate(swapped, requiredCodeSets: [Self.healthKitValueSet: [Data(sample.healthKitSource.utf8)]])
        #expect(excluded.outcome == .invalid)
        #expect(excluded.diagnostics.contains { $0.code == "profile.required-binding" })
        let alias = text.replacingOccurrences(of: "HKQuantityTypeIdentifier", with: "H\u{212A}QuantityTypeIdentifier")
        let aliasResult = validate(alias, requiredCodeSets: complete)
        #expect(aliasResult.outcome == .invalid)
        #expect(aliasResult.diagnostics.contains { $0.code == "profile.required-binding" })

        let withings = validate(sample.observation(from: WearableProfileValidatorTests.withings))
        #expect(withings.outcome == .indeterminate)
        #expect(withings.diagnostics.contains { $0.code == "profile.unsupported-claim" })
        let google = sample.observation(from: WearableProfileValidatorTests.withings)
            .replacingOccurrences(
                of: "/withings/StructureDefinition/withings-observation",
                with: "/google-health/StructureDefinition/google-health-observation"
            )
            .replacingOccurrences(of: #""valueCode": "withings""#, with: #""valueCode": "google-health-api""#)
            .replacingOccurrences(of: "withings/getmeas:11", with: "google-health-api/heart-rate-variability")
        let googleResult = validate(google)
        #expect(googleResult.outcome == .indeterminate)
        #expect(googleResult.diagnostics.contains { $0.code == "profile.unsupported-claim" })
        let dualClaim = text.replacingOccurrences(
            of: "grove-mobile-\(sample.measurement)\"",
            with: "grove-mobile-\(sample.measurement)\",\"https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-\(sample.other.measurement)\""
        )
        #expect(validate(dualClaim).outcome == .indeterminate)
    }

    @Test(arguments: Sample.all)
    func healthKitMotionContextStillRequiresActualHeartRateCode(sample: Sample) {
        let component = """
            "component":[{"code":{"coding":[{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key",
            "code":"HKMetadataKeyHeartRateMotionContext"}]},"valueCodeableConcept":{"coding":[
            {"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-heart-rate-motion-context","code":"sedentary"}]}}],
            """
        let input = sample.observation(from: WearableProfileValidatorTests.healthKit)
            .replacingOccurrences(of: #""status": "final","#, with: component + #""status": "final","#)
        let result = validate(input)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "healthkit-motion-context-1" })
        #expect(!result.diagnostics.contains { $0.code == "profile.motion-context-binding" })
    }

    @Test(arguments: Sample.all)
    func graphAndUnexecutedOptionalCategoryRemainIndeterminate(sample: Sample) throws {
        let extraCategory = sample.observation().replacingOccurrences(of: #""status": "final","#, with: #""status":"final","# + Self.category)
        let category = validate(extraCategory)
        #expect(category.outcome == .indeterminate)
        #expect(category.diagnostics.contains { $0.code == "profile.category-coverage" })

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
        #expect(result.diagnostics.contains { $0.code == "profile.device-parent-coverage" && $0.location.hasSuffix(".parent") })
        let remaining = result.diagnostics.filter {
            !["profile.device-coding-display", "profile.device-parent-coverage"].contains($0.code)
        }
        #expect(remaining.map(\.code) == ["profile.graph-coverage"], "\(result.diagnostics)")
        #expect(graph.json == record.json)
    }
}
