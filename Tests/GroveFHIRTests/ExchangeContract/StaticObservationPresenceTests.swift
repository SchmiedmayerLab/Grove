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

struct StaticObservationPresenceTests {
    private typealias Generated = GeneratedStaticObservationPresenceInvariants

    private let mobile = GeneratedStaticMobileObservationInvariants.profile
    private let generic = [
        "org.grovealliance.fhir.google-health#0.10.0",
        "https://grovealliance.org/fhir/google-health/StructureDefinition/google-health-observation",
        "0.10.0"
    ]
    private let heartRate = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/heartrate", "4.0.1"]
    private let bloodPressure = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/bp", "4.0.1"]
    private let metadata = #"{"extension":[{"url":"http://hl7.org/fhir/StructureDefinition/data-absent-reason","valueCode":"unknown"}]}"#

    private func resource(_ fields: String) throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data(("{\"resourceType\":\"Observation\"" + fields + "}").utf8))
    }

    private func evaluate(
        _ fields: String, profile: [String] = [], budget: Int = 4_096
    ) throws -> InheritedInvariantEvaluator.Evaluation {
        let object = try #require(resource(fields).object)
        var remaining = budget
        return StaticObservationPresenceEvaluator.evaluate(object, profileIdentity: profile.isEmpty ? mobile : profile, remaining: &remaining)
    }

    private func findings(_ result: InheritedInvariantEvaluator.Evaluation, _ id: Int) -> [InheritedInvariantFinding] {
        result.findings.filter { $0.rule.id == id }
    }

    @Test(arguments: [
        ("", true, false),
        (#","valueQuantity":{"value":0}"#, true, true),
        (#","dataAbsentReason":{"text":"unknown"}"#, true, true),
        (#","valueQuantity":{"value":0},"dataAbsentReason":{"text":"unknown"}"#, false, true),
        (#","component":[{"code":{"text":"empty"}}]"#, true, false),
        (#","component":[{"code":{"text":"empty"}},{"code":{"text":"valued"},"valueBoolean":false}]"#, true, true),
        (#","component":[{"code":{"text":"absent"},"dataAbsentReason":{"text":"unknown"}}]"#, true, true),
        (#","hasMember":[{"reference":"Observation/example"}]"#, true, true)
    ])
    func rootRulesUseActualPresence(_ fields: String, _ exclusive: Bool, _ resultPresent: Bool) throws {
        let result = try evaluate(fields)
        #expect(findings(result, 625).map(\.passed) == [exclusive])
        #expect(findings(result, 627).map(\.passed) == [resultPresent])
        #expect(result.notApplicable.sorted() == [1222, 1246, 1253])
        #expect(result.unresolved.isEmpty)
    }

    @Test
    func primitivesWithOnlyExtensionsArePresent() throws {
        let root = try evaluate(#","_valueString":"# + metadata + #","dataAbsentReason":{"text":"unknown"}"#, profile: generic)
        #expect(findings(root, 625).map(\.passed) == [false])
        #expect(findings(root, 627).map(\.passed) == [true])
        let component = try evaluate(#","component":[{"code":{"text":"first"}},{"code":{"text":"second"},"_valueString":"# + metadata + "}]")
        #expect(findings(component, 627).map(\.passed) == [true])
        let range = try evaluate(#","referenceRange":[{"_text":"# + metadata + #"},{"low":{"value":1,"_comparator":"# + metadata + "}}]")
        #expect(findings(range, 1222).map(\.passed) == [true, true])
        #expect(findings(range, 1246).map(\.passed) == [false])
        #expect(findings(range, 1246).map(\.occurrenceIndices) == [[1, 0]])
        let high = try evaluate(#","referenceRange":[{"high":{"value":1,"_comparator":"# + metadata + "}}]")
        #expect(findings(high, 1253).map(\.passed) == [false])
    }

    @Test
    func physicalRangeAndQuantityContexts() throws {
        let fields = #"""
        ,"referenceRange":[
          {"low":{"value":1,"comparator":"<"}},
          {"high":{"value":2}},
          {"type":{"text":"informational"}},
          {"low":{"value":1},"high":{"value":2,"comparator":">"}}
        ]
        """#
        let result = try evaluate(fields)
        #expect(findings(result, 1222).map(\.passed) == [true, true, false, true])
        #expect(findings(result, 1222).map(\.occurrenceIndices) == [[0], [1], [2], [3]])
        #expect(findings(result, 1246).map(\.passed) == [false, true])
        #expect(findings(result, 1246).map(\.occurrenceIndices) == [[0, 0], [3, 0]])
        #expect(findings(result, 1253).map(\.passed) == [true, false])
        #expect(findings(result, 1253).map(\.occurrenceIndices) == [[1, 0], [3, 0]])
        #expect(result.unresolved.isEmpty)
    }

    @Test(arguments: [
        #","valueString":"other arm""#,
        #","valueQuantity":{"value":12},"valueString":"second""#,
        #","_valueQuantity":{"id":"invalid"}"#,
        #","valueMystery":"invalid""#,
        #","valueQuantity":null"#
    ])
    func unsupportedChoiceDefers(_ fields: String) throws {
        let result = try evaluate(fields)
        #expect(result.unresolved.contains(625))
        #expect(result.unresolved.contains(627))
        #expect(findings(result, 625).isEmpty)
        #expect(findings(result, 627).isEmpty)
    }

    @Test(arguments: [
        #","referenceRange":[{"_text":null}]"#,
        #","referenceRange":[{"_text":{"id":"placeholder"}}]"#,
        #","referenceRange":[{"_text":{"extension":[{}]}}]"#,
        #","referenceRange":[{"_text":{"extension":[{"url":"http://example.org/extension","unknown":"value"}]}}]"#,
        #","referenceRange":[{"modifierExtension":[{}],"text":"unsafe"}]"#
    ])
    func unprovedMetadataAndModifiersDefer(_ fields: String) throws {
        let result = try evaluate(fields)
        #expect(result.unresolved.contains(1222))
        #expect(findings(result, 1222).isEmpty)
    }

    @Test
    func partialRangeAndBudgetDoNotEstablishWholeRule() throws {
        let fields = #","referenceRange":[{"low":{"value":1}},{"low":null,"high":{"value":2}}]"#
        let result = try evaluate(fields)
        #expect(result.unresolved.contains(1222))
        #expect(result.unresolved.contains(1246))
        #expect(findings(result, 1246).isEmpty)
        #expect(findings(result, 1253).map(\.occurrenceIndices) == [[1, 0]])

        let budget = try evaluate(#","referenceRange":[{"low":{"value":1}},{"low":{"value":2}}]"#, budget: 0)
        #expect(budget.findings.isEmpty)
        #expect(budget.unresolved.sorted() == [625, 627, 1222, 1246, 1253])
        let exhaustedLater = try evaluate(#","referenceRange":[{"low":{"value":1}},{"low":{"value":2}}]"#, budget: 7)
        #expect(exhaustedLater.unresolved.contains(1222))
        #expect(findings(exhaustedLater, 1222).isEmpty)
    }

    @Test
    func effectiveProfileAndExactRuleIdentity() throws {
        let input = #","valueQuantity":{"value":1},"dataAbsentReason":{"text":"unknown"}"#
        let core = try evaluate(input, profile: heartRate)
        let selected = try evaluate(input)
        let coreFinding = try #require(core.findings.first)
        #expect(core.findings.count == 1)
        #expect(coreFinding.rule.id == 625)
        #expect(coreFinding.passed == false)
        #expect(coreFinding.rule != findings(selected, 625).first?.rule)
        let rule = try #require(Generated.rules.first { $0.id == 625 })
        let canonical = String(decoding: LosslessJSONValue.array(heartRate.map { .string($0) }).canonicalBytes(), as: UTF8.self)
        #expect(coreFinding.rule == ProfileRuleIdentity.bound(id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: canonical))
        let prohibited = try evaluate(input, profile: bloodPressure)
        #expect(prohibited.unresolved == [625])
        #expect(prohibited.findings.isEmpty)
        let unselected = try evaluate(input, profile: ["unselected"])
        #expect(unselected.findings.isEmpty && unselected.unresolved.isEmpty && unselected.notApplicable.isEmpty)
        #expect(Generated.plans.count == 4)
        #expect(Generated.rules.count == 5)
    }

    @Test
    func unsupportedEffectiveSampledDataAndSlicedComponents() throws {
        let sensor = [
            "org.grovealliance.fhir.sensor#0.10.0",
            "https://grovealliance.org/fhir/sensor/StructureDefinition/grove-sensor-sampled-data-observation",
            "0.10.0"
        ]
        let unsupported = try evaluate(#","valueSampledData":{"data":"1"}"#, profile: sensor)
        #expect(unsupported.unresolved.contains(625))
        #expect(unsupported.unresolved.contains(627))
        let absent = try evaluate(#","hasMember":[{"reference":"Observation/example"}]"#, profile: sensor)
        #expect(findings(absent, 627).map(\.passed) == [true])
        let sliced = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-apple-exercise-time",
            "0.10.0"
        ]
        let component = try evaluate(#","component":[{"code":{"text":"result"},"valueBoolean":false}]"#, profile: sliced)
        #expect(findings(component, 627).map(\.passed) == [true])
    }

    @Test(arguments: [
        ("org.grovealliance.fhir.mobile#0.10.0", "Observation-GroveMobileWriterRecordIdentityExample"),
        ("org.grovealliance.fhir.healthkit#0.10.0", "Observation-HealthKitHeartRateObservationExample")
    ])
    func pinnedGuideObservations(package: String, example: String) throws {
        guard let assets = ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] else {
            return
        }
        let url = URL(fileURLWithPath: assets).appendingPathComponent("cache/\(package)/package/examples/\(example).json")
        let resource = try LosslessJSONValue(parsing: Data(contentsOf: url))
        let root = try #require(resource.object)
        var remaining = 4_096
        let selected = StaticObservationPresenceEvaluator.evaluate(root, profileIdentity: mobile, remaining: &remaining)
        #expect(findings(selected, 625).map(\.passed) == [true])
        #expect(findings(selected, 627).map(\.passed) == [true])
        #expect(selected.notApplicable.sorted() == [1222, 1246, 1253])
        let structural = try #require(StructuralRuleEvaluator.evaluate(resource, profileIdentity: mobile))
        #expect(structural.invariantFindings.filter { $0.rule.id == 625 || $0.rule.id == 627 }.map(\.passed) == [true, true])
    }

    @Test
    func structuralAccountingCountsRulesRatherThanOccurrences() throws {
        let fields = #","valueQuantity":{"value":1},"referenceRange":[{"low":{"value":1}},{"low":{"value":2}}]"#
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[mobile])
        let result = try #require(StructuralRuleEvaluator.evaluate(resource(fields), profileIdentity: mobile))
        #expect(result.invariantFindings.filter { $0.rule.id == 1246 }.count == 2)
        #expect(result.notApplicableRuleIDs.contains(1253))
        let rootRules = Set(GeneratedStaticMobileObservationInvariants.rules.map(\.id))
        let presenceRules = Set(Generated.rules.map(\.id))
        let opaque = OpaqueIdentifierInvariant.fields(for: GeneratedStaticMobileObservationInvariants.canonicalProfile)
        let identifierRules = Set(opaque.values.flatMap { $0 })
        #expect(rootRules == [626, 632, 633, 634])
        #expect(presenceRules == [625, 627, 1222, 1246, 1253])
        #expect(identifierRules == [827, 880, 933])
        let containmentRules = Set(StaticDomainContainmentEvaluator.ruleIDs(for: mobile))
        #expect(containmentRules == [620, 622, 623])
        let accounted = rootRules.union(presenceRules).union(identifierRules).union(containmentRules)
        #expect(accounted.count == 15)
        let reported = Set(result.invariantFindings.map(\.rule.id) + result.notApplicableRuleIDs + result.unresolvedRuleIDs)
        #expect(accounted.isSubset(of: reported))
        let residualIDs = Set((GeneratedProfileValidation.ordinaryParentAbsenceProfiles[mobile] ?? []).flatMap(\.ruleIDs))
        let ordinaryAbsent = residualIDs.intersection(result.notApplicableRuleIDs)
        #expect(accounted.isDisjoint(with: ordinaryAbsent))
        let presentBounds = result.findings.filter { [1224, 1225].contains($0.rule.id) }
        #expect(Set(presentBounds.map(\.rule.id)) == [1224, 1225])
        #expect(presentBounds.allSatisfy { $0.passed && $0.occurrenceCount == 2 })
        let prior = accounted.union(ordinaryAbsent).union(presentBounds.map(\.rule.id))
        let empty = try conditionalOccurrenceEvidenceIDs(result, excluding: prior)
        #expect(!empty.isEmpty)
        let previousUnmapped = definition.unmappedRuleCount - accounted.count - ordinaryAbsent.count - presentBounds.count
        let metadata = Set(result.sourceModifierMetadataRuleIDs)
        #expect(metadata == [768, 774, 976, 983])
        #expect(metadata.isDisjoint(with: prior.union(empty)))
        #expect(result.unmappedRuleCount == previousUnmapped - empty.count - metadata.count)
        #expect(!result.complete)
    }
}
