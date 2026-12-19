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

struct BloodPressureValidationTests {
    enum Adapter: CaseIterable, Sendable {
        case mobile
        case healthKit
        case withings
    }

    private static let systolic = """
        {"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]},
        "valueQuantity":{"value":118,"unit":"mmHg","system":"http://unitsofmeasure.org","code":"mm[Hg]"}}
        """
    private static let diastolic = """
        {"code":{"coding":[{"system":"http://loinc.org","code":"8462-4"}]},
        "valueQuantity":{"value":76,"unit":"mmHg","system":"http://unitsofmeasure.org","code":"mm[Hg]"}}
        """
    private static let absent = #""dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown"}]}"#
    private static let topQuantity = #""valueQuantity": {"value": 72, "unit": "beats/minute", "system": "http://unitsofmeasure.org", "code": "/min"}"#

    private func observation(_ components: [String], adapter: Adapter = .mobile) -> String {
        let base: String
        switch adapter {
        case .mobile: base = WearableProfileValidatorTests.mobile
        case .healthKit: base = WearableProfileValidatorTests.healthKit
        case .withings: base = WearableProfileValidatorTests.withings
        }
        return base.replacingOccurrences(of: "grove-mobile-heart-rate", with: "grove-mobile-blood-pressure")
            .replacingOccurrences(of: "8867-4", with: "85354-9")
            .replacingOccurrences(of: "HKQuantityTypeIdentifierHeartRate", with: "HKCorrelationTypeIdentifierBloodPressure")
            .replacingOccurrences(of: "withings/getmeas:11", with: "withings/getmeas:9+10")
            .replacingOccurrences(of: Self.topQuantity, with: "\"component\":[\(components.joined(separator: ","))]")
    }

    private func validate(_ components: [String], adapter: Adapter = .mobile) -> ProfileValidationResult {
        validate(observation(components, adapter: adapter))
    }

    private func validate(_ text: String, requiredCodeSets: [String: Set<Data>] = [:]) -> ProfileValidationResult {
        WearableProfileValidator.validate(observationJSON: Data(text.utf8), requiredCodeSets: requiredCodeSets)
    }

    private func absentComponent(_ code: String) -> String {
        "{\"code\":{\"coding\":[{\"system\":\"http://loinc.org\",\"code\":\"\(code)\"}]},\(Self.absent)}"
    }

    @Test(arguments: Adapter.allCases)
    func exactPanelAndUnorderedNamedSlices(adapter: Adapter) {
        for components in [[Self.systolic, Self.diastolic], [Self.diastolic, Self.systolic]] {
            let result = validate(components, adapter: adapter)
            #expect(result.outcome == .valid, "\(result.diagnostics)")
        }
        let otherUnitText = Self.systolic.replacingOccurrences(of: "mmHg", with: "millimetres of mercury")
        #expect(validate([otherUnitText, Self.diastolic], adapter: adapter).outcome == .valid)
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test(arguments: Adapter.allCases)
    func namedQuantityFieldsAreRequiredByTheImposedProfile(adapter: Adapter) {
        for (original, other) in [(Self.systolic, Self.diastolic), (Self.diastolic, Self.systolic)] {
            for (member, deletion) in [
                ("unit", #""unit":"mmHg","#),
                ("system", #""system":"http://unitsofmeasure.org","#),
                ("value", original == Self.systolic ? #""value":118,"# : #""value":76,"#),
                ("code", #","code":"mm[Hg]""#)
            ] {
                let result = validate([original.replacingOccurrences(of: deletion, with: ""), other], adapter: adapter)
                #expect(result.outcome == .invalid, "\(result.diagnostics)")
                #expect(result.diagnostics.contains { $0.code == "profile.quantity-required" && $0.location.hasSuffix(".valueQuantity." + member) })
            }
        }
        let wrong = Self.systolic.replacingOccurrences(of: "mm[Hg]", with: "kPa")
        let result = validate([wrong, Self.diastolic], adapter: adapter)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.quantity-unit" })
    }

    @Test
    func missingDuplicateAndAmbiguousSliceMembership() {
        for components in [
            [Self.systolic], [Self.diastolic], [Self.systolic, Self.systolic, Self.diastolic], [Self.systolic, Self.diastolic, Self.diastolic]
        ] {
            let result = validate(components)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "profile.panel-component-slice" })
        }
        let wrongSystem = Self.systolic.replacingOccurrences(of: "http://loinc.org", with: "urn:example:wrong")
        #expect(validate([wrongSystem, Self.diastolic]).diagnostics.contains { $0.code == "profile.panel-component-slice" })
        let coding = #"{"system":"http://loinc.org","code":"8480-6"}"#
        let other = #"{"system":"http://loinc.org","code":"8462-4"}"#
        let ambiguous = Self.systolic.replacingOccurrences(of: coding, with: coding + "," + other)
        let ambiguousResult = validate([ambiguous, Self.diastolic])
        #expect(ambiguousResult.outcome == .invalid)
        #expect(ambiguousResult.diagnostics.contains { $0.code == "profile.panel-component-ambiguous" })
        let repeated = Self.systolic.replacingOccurrences(of: coding, with: coding + "," + coding)
        let repeatedResult = validate([repeated, Self.diastolic])
        #expect(repeatedResult.outcome == .invalid)
        #expect(repeatedResult.diagnostics.contains { $0.code == "profile.panel-component-code" })
    }

    @Test(arguments: Adapter.allCases)
    func everyNamedComponentCanCarryAnAbsentReason(adapter: Adapter) {
        let absentSystolic = absentComponent("8480-6")
        let absentDiastolic = absentComponent("8462-4")
        for components in [[absentSystolic, Self.diastolic], [Self.systolic, absentDiastolic], [absentSystolic, absentDiastolic]] {
            let result = validate(components, adapter: adapter)
            #expect(result.outcome == .valid, "\(result.diagnostics)")
        }
        let missing = #"{"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]}}"#
        let result = validate([missing, Self.diastolic], adapter: adapter)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "vs-3" })
        let wrongChoice = #"{"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]},"valueString":"118"}"#
        let choice = validate([wrongChoice, Self.diastolic], adapter: adapter)
        #expect(choice.outcome == .invalid)
        #expect(choice.diagnostics.contains { $0.code == "profile.panel-component-value" })
        let comparator = Self.systolic.replacingOccurrences(of: #""value":118,"#, with: #""value":118,"comparator":"<","#)
        let comparison = validate([comparator, Self.diastolic], adapter: adapter)
        #expect(comparison.outcome == .indeterminate)
        #expect(comparison.diagnostics.contains { $0.code == "profile.quantity-comparator-coverage" })
    }

    @Test
    func openSlicesAreNotSubjectToNamedQuantityRestrictions() {
        let mean = """
            {"code":{"coding":[{"system":"http://loinc.org","code":"8478-0"}]},
             "valueQuantity":{"value":90,"system":"http://unitsofmeasure.org","code":"mm[Hg]"}}
            """
        let textual = #"{"code":{"coding":[{"system":"http://loinc.org","code":"8478-0"}]},"valueString":"other"}"#
        for extra in [mean, textual] {
            let result = validate([Self.systolic, extra, Self.diastolic])
            #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
            #expect(result.diagnostics.contains { $0.code == "profile.component-coverage" })
            #expect(!result.diagnostics.contains { $0.code == "profile.quantity-required" || $0.code == "profile.panel-component-value" })
        }
        let openMissing = #"{"code":{"coding":[{"system":"http://loinc.org","code":"8478-0"}]}}"#
        let missing = validate([Self.systolic, Self.diastolic, openMissing])
        #expect(missing.outcome == .invalid)
        #expect(missing.diagnostics.contains { $0.code == "vs-3" && $0.location == "Observation.component[2]" })
    }

    @Test(arguments: Adapter.allCases)
    func topLevelValueForbiddenAndDateTimeRequired(adapter: Adapter) {
        let text = observation([Self.systolic, Self.diastolic], adapter: adapter)
        for added in [
            #""valueQuantity":{"value":90,"system":"http://unitsofmeasure.org","code":"mm[Hg]"},"#,
            #""valueString":"118/76","#
        ] {
            let result = validate(text.replacingOccurrences(of: #""status": "final","#, with: added + #""status": "final","#))
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "profile.panel-top-level-value" })
        }
        let primitiveMetadata = text.replacingOccurrences(of: #""status": "final","#, with: #""_valueString":{"id":"absent"},"status":"final","#)
        #expect(validate(primitiveMetadata).outcome != .valid)
        let period = text.replacingOccurrences(
            of: #""effectiveDateTime": "2026-08-19T10:30:00.251-07:00""#,
            with: #""effectivePeriod":{"start":"2026-08-19T10:30:00-07:00","end":"2026-08-19T10:31:00-07:00"}"#
        )
        let wrong = validate(period)
        #expect(wrong.outcome == .invalid)
        #expect(wrong.diagnostics.contains { $0.code == "profile.effective-choice" })
    }

    @Test
    func catalogKnownCrossMeasurementAndUngroupedMemberSourcesAreRejected() {
        for (adapter, source, wrong, valueSet) in [
            (Adapter.healthKit, "HKCorrelationTypeIdentifierBloodPressure", "HKQuantityTypeIdentifierBodyMass",
             "https://grovealliance.org/fhir/healthkit/ValueSet/healthkit-source-type"),
            (Adapter.withings, "withings/getmeas:9+10", "withings/getmeas:1",
             "https://grovealliance.org/fhir/providers/ValueSet/provider-source-type")
        ] {
            let text = observation([Self.systolic, Self.diastolic], adapter: adapter)
            let complete = [valueSet: Set([Data(source.utf8), Data(wrong.utf8)])]
            #expect(validate(text, requiredCodeSets: complete).outcome == .valid)
            let substituted = text.replacingOccurrences(of: source, with: wrong)
            for result in [validate(substituted), validate(substituted, requiredCodeSets: complete)] {
                #expect(result.outcome == .invalid)
                #expect(result.diagnostics.contains { $0.code == "profile.source-dispatch" })
            }
        }
        let withings = observation([Self.systolic, Self.diastolic], adapter: .withings)
        for member in ["withings/getmeas:9", "withings/getmeas:10"] {
            let result = validate(withings.replacingOccurrences(of: "withings/getmeas:9+10", with: member))
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "profile.source-dispatch" })
        }
    }

    @Test
    func rootCodeCategoryAndExactNamedDecimal() {
        let text = observation([Self.systolic, Self.diastolic])
        let wrongCode = validate(text.replacingOccurrences(of: "85354-9", with: "8867-4"))
        #expect(wrongCode.outcome == .invalid)
        #expect(wrongCode.diagnostics.contains { $0.code == "profile.measurement-code" })
        let wrongCategory = validate(text.replacingOccurrences(of: "vital-signs", with: "activity"))
        #expect(wrongCategory.outcome == .invalid)
        #expect(wrongCategory.diagnostics.contains { $0.code == "profile.vital-sign-category" })

        let fractional = Self.systolic.replacingOccurrences(of: #""value":118"#, with: #""value":118.0000000000000001"#)
        #expect(validate([fractional, Self.diastolic]).outcome == .valid)
        let overprecision = Self.systolic.replacingOccurrences(
            of: #""value":118"#, with: #""value":118.000000000000000000000000000000000000001"#
        )
        #expect(validate([overprecision, Self.diastolic]).outcome != .valid)
    }

    @Test
    func panelGraphRetainsBytesAndSupportingProfilesDefer() throws {
        let assembler = try ExchangeRecordFixtures.assembler()
        var output = try JSONDecoder().decode(Observation.self, from: Data(observation([Self.systolic, Self.diastolic]).utf8))
        output.identifier = nil
        output.subject = nil
        output.id = nil
        let draft = ExchangeRecordDraft(
            instant: ExchangeRecordFixtures.instant,
            sourceRecord: try assembler.envelope.scope.sourceRecord(sourceType: "blood-pressure", nativeRecordID: "record-1"),
            outputs: [ExchangeOutputDraft(role: "primary", resource: .observation(output))]
        )
        let record = try assembler.assemble(draft).record
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let result = WearableProfileValidator.validate(graph: graph)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.device-parent-coverage" && $0.location.hasSuffix(".parent") })
        let remaining = result.diagnostics.filter {
            !["profile.device-coding-display", "profile.device-parent-coverage"].contains($0.code)
        }
        #expect(remaining.map(\.code) == ["profile.graph-coverage", "profile.provenance-assembler-target"], "\(result.diagnostics)")
        #expect(remaining.contains { $0.code == "profile.provenance-assembler-target" && $0.location.hasSuffix(".resource.agent[0].who") })
        #expect(graph.json == record.json)
    }
}
