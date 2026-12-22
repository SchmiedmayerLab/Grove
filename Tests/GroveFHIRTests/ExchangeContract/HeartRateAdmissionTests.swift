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

struct HeartRateAdmissionTests {
    private static let mobile = WearableProfileValidatorTests.mobile

    private func adding(_ member: String, to text: String = Self.mobile) -> Data {
        Data(text.replacingOccurrences(of: #""status": "final","#, with: member + ",\"status\":\"final\",").utf8)
    }

    private func compact(_ bytes: Data, budget: Int = 4096) throws -> AdmissionSummary {
        let written = try LosslessJSONValue(parsing: bytes)
        let root = try #require(written.object)
        let (_, adapter) = try #require(ScalarObservationProfile.claim(in: root))
        var remaining = budget
        return HeartRateAdmission.evaluate(written: written, adapter: adapter, typed: nil, remaining: &remaining)
    }

    @Test
    func standaloneModelFailureStillReportsDefinitiveWrittenRules() throws {
        let missingCode = adding(#""component":[{"id":"component","valueQuantity":{"value":1}}]"#)
        let identifierUse = Data(Self.mobile.replacingOccurrences(of: #""type": {"coding": [{"system"#, with: #""use":"Official","type": {"coding": [{"system"#).utf8)
        for (bytes, rule, location) in [
            (missingCode, 1319, "Observation.component[0].code"),
            (identifierUse, 806, "Observation.identifier[0].use")
        ] {
            let compact = try compact(bytes)
            #expect(compact.failures.contains { $0.ruleID == rule && $0.location == location })
            let result = WearableProfileValidator.validate(observationJSON: bytes)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.location == location && $0.reason.contains("rule \(rule) failed") })
            if rule == 1319 {
                #expect(result.diagnostics.contains { $0.code == "profile.model-decode" })
            }
            #expect(!compact.complete)
        }
        let corrected = Data(String(decoding: identifierUse, as: UTF8.self).replacingOccurrences(of: "Official", with: "official").utf8)
        #expect(try compact(corrected).failures.allSatisfy { $0.ruleID != 806 })
    }

    @Test
    func elementAndExtensionFailuresAreAddedToPublicDiagnostics() throws {
        let period = Data(Self.mobile.replacingOccurrences(of: #""type": {"coding": [{"system"#, with: #""period":{"id":"only"},"type": {"coding": [{"system"#).utf8)
        let emptyExtension = adding(#""extension":[{"url":"https://example.org/extension"}]"#)
        for (bytes, rule, location) in [
            (period, 779, "Observation.identifier[0].period"),
            (emptyExtension, 670, "Observation.extension[0]")
        ] {
            let summary = try compact(bytes)
            #expect(summary.failures.contains { $0.ruleID == rule && $0.location == location })
            let result = WearableProfileValidator.validate(observationJSON: bytes)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "profile.generated-inherited" && $0.location == location })
        }
        let validExtension = adding(#""extension":[{"url":"https://example.org/extension","valueCode":"yes"}]"#)
        #expect(try compact(validExtension).failures.allSatisfy { $0.ruleID != 670 })
    }

    @Test
    func adapterAndStaticPlansKeepTypedDiagnostics() throws {
        let issued = adding(#""issued":"2026-08-19T17:30:00Z""#, to: WearableProfileValidatorTests.healthKit)
        #expect(try compact(issued).failures.contains { $0.ruleID == 1385 })
        #expect(WearableProfileValidator.validate(observationJSON: issued).diagnostics.contains { $0.code == "profile.adapter-issued" })
        let code = Data(Self.mobile.replacingOccurrences(of: #""code": "8867-4"}"#, with: #""code": "8867-4"},{"system":"https://example.org/foreign","code":"x"}"#).utf8)
        let bodySite = adding(#""bodySite":{"coding":[{"system":"https://example.org/foreign","code":"x"}]}"#)
        let method = adding(#""method":{"coding":[{"system":"https://example.org/foreign","code":"x"}]}"#)
        let component = adding(#""component":[{"code":{"coding":[{"system":"http://loinc.org","code":"8867-4"}]},"valueQuantity":{"value":70,"system":"http://unitsofmeasure.org","code":"/min"}}]"#)
        for (bytes, rule, key) in [
            (code, 632, "grove-mobile-code-system-1"), (bodySite, 633, "grove-mobile-body-site-1"),
            (method, 634, "grove-mobile-method-1"), (component, 626, "obs-7")
        ] {
            #expect(try compact(bytes).failures.contains { $0.ruleID == rule && $0.kind == .staticInvariant })
            let result = WearableProfileValidator.validate(observationJSON: bytes)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.filter { $0.code == key }.count == 1)
        }
    }

    @Test
    func compactAndDetailedDefinitiveEvidenceAgreeOnLiteralControl() throws {
        let bytes = adding(#""extension":[{"url":"https://example.org/extension"}]"#)
        let detailed = WearableProfileValidator.validateWithStructuralRuleEvidence(observationJSON: bytes, requiredCodeSets: [:])
        let evidence = try #require(detailed.evidence)
        let written = try LosslessJSONValue(parsing: bytes)
        var failed = Set<Int>()
        for profile in evidence.profiles {
            failed.formUnion(profile.findings.filter { !$0.passed }.map(\.rule.id))
            failed.formUnion(profile.invariantFindings.filter { !$0.passed }.map(\.rule.id))
            if let binding = RequiredBindingEvaluator.evaluate(written, profileIdentity: profile.identity) {
                failed.formUnion(binding.findings.filter { $0.occurrences.contains { $0.membership == .nonmember } }.map(\.ruleID))
            }
        }
        let summary = try compact(bytes)
        #expect(Set(summary.failures.map(\.ruleID)) == failed)
        #expect(detailed.result == WearableProfileValidator.validate(observationJSON: bytes))
        #expect(Set(summary.failures).count == summary.failures.count)
    }

    @Test
    func implicitRulesAndPrimitiveCompanionDeferGeneratedAdmission() throws {
        let missingCode = #""component":[{"id":"component","valueQuantity":{"value":1}}]"#
        let controls = [
            #""implicitRules":"https://example.org/fhir/rules""#,
            #""_implicitRules":{"extension":[{"url":"https://example.org/fhir/StructureDefinition/unknown-rules","valueUri":"https://example.org/fhir/rules"}]}"#
        ]
        let identity = GeneratedStaticMobileObservationInvariants.profile
        for modifier in controls {
            let bytes = adding(missingCode + "," + modifier)
            let written = try LosslessJSONValue(parsing: bytes)
            let root = try #require(written.object)
            #expect(try compact(bytes).failures.isEmpty)
            #expect(StructuralRuleEvaluator.evaluate(written, profileIdentity: identity) == nil)
            #expect(RequiredBindingEvaluator.evaluate(written, profileIdentity: identity) == nil)
            let healthKitIdentity = ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-observation", "0.10.0"]
            let healthKitWritten = try LosslessJSONValue(parsing: adding(modifier, to: WearableProfileValidatorTests.healthKit))
            #expect(RequiredBindingEvaluator.evaluateSourceTypeExtensions(healthKitWritten, hostIdentity: healthKitIdentity) == nil)
            var budget = 4096
            #expect(StaticMobileInvariantEvaluator.evaluate(root, profileIdentity: identity, remaining: &budget).findings.isEmpty)
            #expect(WearableProfileValidator.validateWithStructuralRuleEvidence(observationJSON: bytes, requiredCodeSets: [:]).evidence == nil)
            let result = WearableProfileValidator.validate(observationJSON: bytes)
            #expect(!result.diagnostics.contains { $0.reason.contains("rule 1319 failed") })
        }
    }

    @Test
    func independentlySelectedNonmemberSurvivesUnresolvedSibling() throws {
        var identifierInput = try #require(JSONSerialization.jsonObject(with: Data(Self.mobile.utf8)) as? [String: Any])
        var identifiers = try #require(identifierInput["identifier"] as? [[String: Any]])
        identifiers[0]["use"] = "Official"
        identifiers.append(["value": "additional", "extension": [["url": "https://example.org/fhir/StructureDefinition/unknown-id", "valueString": "additional"]]])
        identifierInput["identifier"] = identifiers
        let identifierBytes = try JSONSerialization.data(withJSONObject: identifierInput)
        let identifierSummary = try compact(identifierBytes)
        let identifierTree = try LosslessJSONValue(parsing: identifierBytes)
        let identifierEvidence = try #require(RequiredBindingEvaluator.evaluate(identifierTree, profileIdentity: GeneratedStaticMobileObservationInvariants.profile))
        for rule in [754, 806] {
            #expect(identifierEvidence.unresolvedRuleIDs.contains(rule))
            #expect(identifierEvidence.findings.contains { $0.ruleID == rule && $0.occurrences.contains { $0.index == 0 && $0.membership == .nonmember } })
            #expect(identifierSummary.failures.contains { $0.ruleID == rule && $0.location == "Observation.identifier[0].use" })
        }
        var source = try #require(JSONSerialization.jsonObject(with: Data(WearableProfileValidatorTests.healthKit.utf8)) as? [String: Any])
        let sourceURL = "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-source-type"
        source["extension"] = [
            ["url": sourceURL, "valueCode": "never-admitted-source-type"],
            ["url": sourceURL, "_valueCode": ["extension": [["url": "https://example.org/extension", "valueString": "additional"]]]]
        ]
        let sourceBytes = try JSONSerialization.data(withJSONObject: source)
        let sourceSummary = try compact(sourceBytes)
        let sourceTree = try LosslessJSONValue(parsing: sourceBytes)
        let healthKit = ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-observation", "0.10.0"]
        let selection = try #require(RequiredBindingEvaluator.evaluateSourceTypeExtensions(sourceTree, hostIdentity: healthKit))
        let evidence = try #require(selection.extensions.first?.evidence)
        #expect(evidence.unresolvedRuleIDs.contains(14823))
        #expect(evidence.findings.contains { $0.ruleID == 14823 && $0.occurrences.contains { $0.index == 0 && $0.membership == .nonmember } })
        #expect(sourceSummary.failures.contains { $0.ruleID == 14823 && $0.location == "Observation.extension[0].valueCode" })
    }

    @Test
    func exactClosureAndDeferral() throws {
        for text in [Self.mobile, WearableProfileValidatorTests.healthKit, WearableProfileValidatorTests.withings] {
            let bytes = Data(text.utf8)
            let summary = try compact(bytes)
            #expect(summary.failures.isEmpty)
            #expect(WearableProfileValidator.validate(observationJSON: bytes).outcome == .valid)
            #expect(!summary.complete)
        }
        let malformed = adding(#""extension":[null]"#)
        #expect(try compact(malformed).failures.allSatisfy { $0.ruleID != 670 })
        let uncertain = adding(#""bodySite":{"coding":[{"system":"urn:unknown","code":"x"}]}"#)
        #expect(try compact(uncertain).failures.allSatisfy { $0.ruleID != 633 })
        #expect(try compact(malformed, budget: 0).failures.isEmpty)
        let modifier = adding(#""modifierExtension":[{"url":"https://example.org/modifier","valueBoolean":true}]"#)
        #expect(try compact(modifier).failures.isEmpty)
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func namedIdentifierSliceBoundsAndAmbiguousSelection() throws {
        let duplicate = Data(Self.mobile.replacingOccurrences(of: "source-output", with: "source-record").utf8)
        let summary = try compact(duplicate)
        #expect(summary.failures.contains { $0.ruleID == 791 && $0.location == "Observation.identifier" })
        let result = WearableProfileValidator.validate(observationJSON: duplicate)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.generated-structural" && $0.reason.contains("rule 791 failed") })
        let detailed = WearableProfileValidator.validateWithStructuralRuleEvidence(observationJSON: duplicate, requiredCodeSets: [:])
        let maximum = try #require(detailed.evidence?.profiles.flatMap(\.findings).first { $0.rule.id == 791 })
        #expect(!maximum.passed && maximum.selectedOccurrenceIndices == [0, 1])
        #expect(detailed.result == result)
        let ambiguous = Data(Self.mobile.replacingOccurrences(
            of: #""code": "source-record"}"#,
            with: #""code": "source-record"},{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}"#
        ).utf8)
        #expect(try compact(ambiguous).failures.allSatisfy { $0.ruleID != 791 && $0.ruleID != 792 })
    }

    @Test
    func sourceTypeHostBindingsAndChoiceApplicabilityStaySeparate() throws {
        let inputs = [
            (WearableProfileValidatorTests.healthKit, "HKQuantityTypeIdentifierHeartRate", 14823),
            (WearableProfileValidatorTests.withings, "withings/getmeas:11", 19181)
        ]
        for (text, code, rule) in inputs {
            let bytes = Data(text.replacingOccurrences(of: code, with: "never-admitted-source-type").utf8)
            let summary = try compact(bytes)
            #expect(summary.failures.contains { $0.ruleID == rule && $0.location.hasSuffix(".valueCode") })
            let result = WearableProfileValidator.validate(observationJSON: bytes)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "profile.generated-binding" && $0.reason.contains("rule \(rule) failed") })
        }
        let foreign = adding(#""extension":[{"url":"https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-source-type","valueCode":"never-admitted-source-type"}]"#)
        #expect(try compact(foreign).failures.allSatisfy { $0.ruleID != 14823 })
        let component = adding(#""component":[{"code":{"text":"other"},"valueQuantity":{"value":1}}]"#)
        let written = try LosslessJSONValue(parsing: component)
        let identity = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/heartrate", "4.0.1"]
        let evidence = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: identity))
        #expect(evidence.choiceApplicability.contains { $0.ruleID == 27282 && $0.occurrences.contains { $0.index == 0 && $0.type == "Quantity" } })
        #expect(try compact(component).failures.allSatisfy { $0.ruleID != 27282 })
    }

    @Test
    func presenceAndOpaqueRulesJoinExistingScalarDiagnostics() throws {
        let coexistence = adding(#""dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"unknown"}]}"#)
        let coexistenceSummary = try compact(coexistence)
        #expect(coexistenceSummary.failures.filter { $0.ruleID == 625 }.count == 1)
        #expect(WearableProfileValidator.validate(observationJSON: coexistence).diagnostics.filter { $0.code == "obs-6" }.count == 1)
        var missing = try #require(JSONSerialization.jsonObject(with: Data(Self.mobile.utf8)) as? [String: Any])
        missing.removeValue(forKey: "valueQuantity")
        let missingResult = try JSONSerialization.data(withJSONObject: missing)
        #expect(try compact(missingResult).failures.filter { $0.ruleID == 627 }.count == 1)
        #expect(WearableProfileValidator.validate(observationJSON: missingResult).diagnostics.filter { $0.code == "grove-mobile-result-1" }.count == 1)
        let ranges = adding(#""referenceRange":[{"type":{"text":"informational"}},{"low":{"value":1,"comparator":"<"}}]"#)
        let rangeSummary = try compact(ranges)
        #expect(rangeSummary.failures.contains { $0.ruleID == 1222 && $0.location == "Observation.referenceRange[0]" })
        #expect(rangeSummary.failures.contains { $0.ruleID == 1246 && $0.location == "Observation.referenceRange[1].low.comparator" })
        let opaque = Data(Self.mobile.replacingOccurrences(of: "v0:test-key:1:ptHr751zWyYfaR2WIvrP1TfnVEK4bInC__ibP_AYfVY", with: "bad").utf8)
        #expect(try compact(opaque).failures.contains { $0.ruleID == 827 && $0.location == "Observation.identifier[0].value" })
        #expect(WearableProfileValidator.validate(observationJSON: opaque).diagnostics.contains { $0.code == "grove-opaque-identifier-value-1" })
    }

    @Test
    func compactSlicedComponentBindingUsesTheSamePartition() throws {
        let identity = ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-observation", "0.10.0"]
        let index = try #require(GeneratedProfileValidation.requiredBindingProfiles[identity])
        let field = try #require(GeneratedProfileValidation.requiredBindingProfileShapes[index].fields.first {
            GeneratedProfileValidation.requiredBindingFields[$0].componentAbsencePartition != nil
        })
        let bytes = Data(#"""
            {"resourceType":"Observation","component":[
              {"code":{"coding":[{"system":"https://example.org/other","code":"other"}]},
               "dataAbsentReason":{"coding":[{"system":"http://terminology.hl7.org/CodeSystem/data-absent-reason","code":"Unknown"}]}},
              {"code":{"text":"unproved selector"},"dataAbsentReason":{"text":"bad"}}]}
            """#.utf8)
        let written = try LosslessJSONValue(parsing: bytes)
        let evidence = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: identity))
        let result = try #require(evidence.findings.first { $0.ruleID == 1326 })
        #expect(result.occurrences.map(\.index) == [0])
        #expect(result.occurrences.map(\.membership) == [.nonmember])
        #expect(evidence.unresolvedRuleIDs.contains(1326))
        var remaining = 4096
        var failures: [AdmissionFailure] = []
        RequiredBindingEvaluator.collectFailures(try #require(written.object), fields: [field], skipping: [], remaining: &remaining, into: &failures)
        #expect(failures == [.init(ruleID: 1326, location: "Observation.component[0].dataAbsentReason", kind: .binding)])
    }

    @Test
    func planRejectsMissingDuplicateAndStaleMappings() throws {
        let applications = GeneratedProfileValidation.heartRateAdmissionApplications
        #expect(HeartRateAdmission.makePlan(adapter: .mobile) != nil)
        #expect(HeartRateAdmission.makePlan(adapter: .healthKit) != nil)
        #expect(HeartRateAdmission.makePlan(adapter: .withings) != nil)
        #expect(HeartRateAdmission.makePlan(adapter: .mobile, applications: Array(applications.dropFirst())) == nil)
        let first = try #require(applications.first)
        #expect(HeartRateAdmission.makePlan(adapter: .mobile, applications: applications + [first]) == nil)
        #expect(HeartRateAdmission.makePlan(adapter: .mobile, staticCoverage: "stale") == nil)
        #expect(HeartRateAdmission.makePlan(adapter: .mobile, inventoryCoverage: "stale") == nil)
    }

    @Test
    func checkedGraphPathsAndModelFallbackPreserveOriginalAndIndex() throws {
        let record = try ExchangeRecordFixtures.record()
        let bytes = try ExchangeRecordFixtures.json(of: record, changing: "Observation") { observation in
            observation["category"] = [["coding": [["system": "http://terminology.hl7.org/CodeSystem/observation-category", "code": "vital-signs"]]]]
            observation["extension"] = (observation["extension"] as? [[String: Any]] ?? []) + [["url": "https://example.org/extension"]]
        }
        let checked = try ExchangeGraph(validating: bytes, kind: .active)
        let result = WearableProfileValidator.validate(graph: checked)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.generated-inherited" && $0.location.hasPrefix("Bundle.entry[") })
        #expect(result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(result == WearableProfileValidator.validate(graphJSON: bytes, kind: .active))
        let attributed = WearableProfileValidator.validateWithBundleRuleEvidence(graph: checked)
        #expect(attributed.result == result)
        let evidence = try #require(attributed.evidence)
        #expect(evidence.provenances.flatMap(\.targets).contains { $0.status == .invalid })
        let observation = try #require(evidence.observations.first)
        #expect(observation.scopedValidation.outcome == .invalid)
        let failures = observation.applications.flatMap { $0.coverage.failedRuleIDs }
        #expect(!failures.isEmpty)
        for application in observation.applications {
            let failed = application.structure.invariantFindings.filter { !$0.passed }.map(\.rule.id)
            #expect(Set(failed).isSubset(of: application.coverage.failedRuleIDs))
            #expect(Set(failed).isDisjoint(with: application.coverage.verifiedRuleIDs))
        }
        #expect(!evidence.complete)
        _ = try ExchangeGraph(validating: bytes, kind: .active) { graph, evaluate in
            #expect(graph.json == bytes)
            #expect(evaluate() == result)
        }
        #expect(checked.json == bytes)
        let modelFailure = try ExchangeRecordFixtures.json(of: record, changing: "Observation") { observation in
            observation["component"] = [["id": "component", "valueQuantity": ["value": 1]]]
        }
        let fallback = WearableProfileValidator.validate(graphJSON: modelFailure, kind: .active)
        #expect(fallback.outcome == .invalid)
        #expect(fallback.diagnostics.contains { $0.code == "profile.graph-model-decode" })
        #expect(fallback.diagnostics.contains { $0.location.hasSuffix(".component[0].code") && $0.reason.contains("rule 1319 failed") })
    }
}
