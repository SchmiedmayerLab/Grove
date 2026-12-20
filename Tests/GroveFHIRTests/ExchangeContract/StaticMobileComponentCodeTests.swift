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

struct StaticMobileComponentCodeTests {
    private typealias Generated = GeneratedStaticMobileObservationInvariants

    private enum Expected {
        case passed, failed, unresolved
    }

    private let coding = #"{"system":"http://loinc.org","code":"8867-4","display":"Heart rate"}"#

    private func observation(
        components: String,
        value: String = #""valueQuantity":{"value":75},"#,
        rootCoding: String? = nil
    ) throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data(
            """
            {"resourceType":"Observation",\(value)"code":{"coding":[\(rootCoding ?? coding)]},"component":\(components)}
            """.utf8
        ))
    }

    private func component(_ coding: String) -> String {
        #"{"code":{"coding":["# + coding + "]}}"
    }

    private func check(_ input: LosslessJSONValue, _ expected: Expected, budget: Int = 4_096) throws {
        let root = try #require(input.object)
        let rule = try #require(Generated.rules.first { $0.field == "component" })
        var remaining = budget
        let evidence = StaticMobileInvariantEvaluator.evaluate(root, profileIdentity: Generated.profile, remaining: &remaining)
        let findings = evidence.findings.filter { $0.rule.id == rule.id }
        if expected == .unresolved {
            #expect(findings.isEmpty)
            #expect(evidence.unresolved.contains(rule.id))
        } else {
            #expect(findings.count == 1)
            #expect(findings.first?.passed == (expected == .passed))
            #expect(findings.first?.occurrenceIndices.isEmpty == true)
            #expect(findings.first?.rule == ProfileRuleIdentity.bound(
                id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: Generated.canonicalProfile
            ))
            #expect(!evidence.unresolved.contains(rule.id))
        }
    }

    @Test
    func fullCodingEqualityAndRootFocus() throws {
        let equal = component(coding)
        let other = component(#"{"system":"http://loinc.org","code":"8867-4","display":"Other display"}"#)
        let noDisplay = component(#"{"system":"http://loinc.org","code":"8867-4"}"#)
        try check(observation(components: "[\(equal)]"), .failed)
        try check(observation(components: "[\(other),\(equal)]"), .failed)
        try check(observation(components: "[\(other),\(noDisplay)]"), .passed)
        try check(observation(components: "[\(equal)]", value: ""), .passed)
        try check(observation(components: "[\(other)]", rootCoding: coding + "," + coding), .passed)
        try check(observation(components: "[\(equal)]", rootCoding: coding + "," + coding), .failed)
    }

    @Test(arguments: [
        #"{"system":"http://loinc.org","code":"8867-4","version":"1"}"#,
        #"{"system":"http://loinc.org","code":"8867-4","userSelected":true}"#,
        #"{"system":"http://loinc.org","code":"8867-4","_code":{"id":"metadata"}}"#,
        #"{"system":"http://loinc.org","code":"8867-4","display":"\u212A"}"#,
        #"{"system":"urn:example:code","code":"8867-4"}"#,
        #"{"system":"http://loinc.org","code":"8867-4","display":"\n"}"#
    ])
    func unprovedCodingDefers(_ uncertain: String) throws {
        try check(observation(components: "[\(component(uncertain))]"), .unresolved)
        try check(observation(components: "[\(component(coding))]", rootCoding: uncertain), .unresolved)
    }

    @Test
    func choiceAndOccurrenceRefusals() throws {
        let equal = component(coding)
        try check(observation(components: "[\(equal)]", value: #""valueString":"unknown","#), .unresolved)
        try check(
            observation(components: "[\(equal)]", value: #""valueQuantity":{"value":75},"valueString":"unknown","#), .unresolved
        )
        try check(observation(components: "[\(equal)]", value: #""valueQuantity":{},"#), .unresolved)
        try check(observation(components: "[\(equal)]", value: #""_valueQuantity":{"id":"bad"},"#), .unresolved)
        try check(observation(components: "[\(equal)]", value: #""valueMystery":"bad","#), .unresolved)
        try check(observation(components: "[null]"), .unresolved)
        try check(observation(components: #"[{"code":{"coding":[]}}]"#), .unresolved)
        try check(observation(components: #"[{"code":{"coding":[null]}}]"#), .unresolved)
        try check(observation(components: #"[{"modifierExtension":[{}],"code":{"text":"unknown"}}]"#), .unresolved)
        try check(observation(components: "[\(equal)]"), .unresolved, budget: 0)
    }

    @Test
    func comparisonBudgetAndScope() throws {
        func collection(_ prefix: String) -> String {
            (0..<30).map { #"{"system":"http://example.org/codes","code":""# + prefix + String($0) + #""}"# }.joined(separator: ",")
        }
        let many = try observation(components: "[\(component(collection("component")))]", rootCoding: collection("root"))
        try check(many, .passed)
        try check(many, .unresolved, budget: 500)
        let root = try #require(many.object)
        let rule = try #require(Generated.rules.first { $0.field == "component" })
        var remaining = 4_096
        let other = StaticMobileInvariantEvaluator.evaluate(root, profileIdentity: ["unselected"], remaining: &remaining)
        #expect(other.findings.isEmpty)
        #expect(!other.unresolved.contains(rule.id))
    }

    @Test(arguments: [
        ("org.grovealliance.fhir.mobile#0.10.0", "Observation-GroveMobileWriterRecordIdentityExample"),
        ("org.grovealliance.fhir.healthkit#0.10.0", "Observation-HealthKitHeartRateObservationExample")
    ])
    func pinnedGuideExamples(package: String, example: String) throws {
        guard let assets = ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"] else {
            return
        }
        let url = URL(fileURLWithPath: assets).appendingPathComponent("cache/\(package)/package/examples/\(example).json")
        let resource = try LosslessJSONValue(parsing: Data(contentsOf: url))
        try check(resource, .passed)
        if package.hasPrefix("org.grovealliance.fhir.mobile") {
            return
        }
        let root = try #require(resource.object)
        let components = try #require(root["component"]?.array)
        var equal = try #require(components.first?.object)
        let code = try #require(root["code"])
        equal["code"] = code
        var changed = root
        changed["component"] = .array(components + [.object(equal)])
        try check(.object(changed), .failed)
        changed.removeValue(forKey: "valueQuantity")
        try check(.object(changed), .passed)
    }

    @Test
    func structuralEvidenceAccountsForOneExactRootRule() throws {
        let rule = try #require(Generated.rules.first { $0.field == "component" })
        let profile = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[Generated.profile])
        let input = try observation(components: "[\(component(coding))]")
        let evidence = try #require(StructuralRuleEvaluator.evaluate(input, profileIdentity: Generated.profile))
        let findings = evidence.invariantFindings.filter { $0.rule.id == rule.id }
        #expect(findings.count == 1)
        #expect(findings.first?.passed == false)
        #expect(findings.first?.occurrenceIndices.isEmpty == true)
        #expect(!evidence.unresolvedRuleIDs.contains(rule.id))
        let mapped = Generated.rules.count + GeneratedStaticObservationPresenceInvariants.rules.count + 3
        let containmentRuleIDs = Set(StaticDomainContainmentEvaluator.ruleIDs(for: Generated.profile))
        #expect(containmentRuleIDs == [620, 622, 623])
        let accounted = Set(evidence.invariantFindings.map(\.rule.id) + evidence.unresolvedRuleIDs + evidence.notApplicableRuleIDs)
        #expect(containmentRuleIDs.isSubset(of: accounted))
        let residualIDs = Set((GeneratedProfileValidation.ordinaryParentAbsenceProfiles[Generated.profile] ?? []).flatMap(\.ruleIDs))
        let ordinaryAbsent = residualIDs.intersection(evidence.notApplicableRuleIDs)
        let presentBounds = evidence.findings.filter { [1294, 1295].contains($0.rule.id) }
        #expect(Set(presentBounds.map(\.rule.id)) == [1294, 1295])
        #expect(presentBounds.allSatisfy { $0.passed && $0.occurrenceCount == 1 })
        let prior = containmentRuleIDs.union(ordinaryAbsent).union(presentBounds.map(\.rule.id))
        let empty = try conditionalOccurrenceEvidenceIDs(evidence, excluding: prior)
        #expect(!empty.isEmpty)
        let previousUnmapped = profile.unmappedRuleCount - mapped - containmentRuleIDs.count - ordinaryAbsent.count - presentBounds.count
        let metadata = Set(evidence.sourceModifierMetadataRuleIDs)
        #expect(metadata == [768, 774, 976, 983])
        #expect(metadata.isDisjoint(with: prior.union(empty)))
        #expect(evidence.unmappedRuleCount == previousUnmapped - empty.count - metadata.count)
        #expect(!evidence.complete)

        let invalidChoice = try observation(components: "[\(component(coding))]", value: #""valueString":"unknown","#)
        let unresolved = try #require(StructuralRuleEvaluator.evaluate(invalidChoice, profileIdentity: Generated.profile))
        #expect(unresolved.unresolvedRuleIDs.contains(rule.id))
        #expect(!unresolved.invariantFindings.contains { $0.rule.id == rule.id })
        let unresolvedOrdinaryAbsent = residualIDs.intersection(unresolved.notApplicableRuleIDs)
        let unresolvedPresent = unresolved.findings.filter { [1294, 1295].contains($0.rule.id) }
        #expect(Set(unresolvedPresent.map(\.rule.id)) == [1294, 1295])
        #expect(unresolvedPresent.allSatisfy { $0.passed && $0.occurrenceCount == 1 })
        let unresolvedPrior = containmentRuleIDs.union(unresolvedOrdinaryAbsent).union(unresolvedPresent.map(\.rule.id))
        let unresolvedEmpty = try conditionalOccurrenceEvidenceIDs(unresolved, excluding: unresolvedPrior)
        let unresolvedMetadata = Set(unresolved.sourceModifierMetadataRuleIDs)
        #expect(unresolvedMetadata == metadata)
        #expect(unresolvedMetadata.isDisjoint(with: unresolvedPrior.union(unresolvedEmpty)))
        #expect(unresolved.unmappedRuleCount + unresolvedOrdinaryAbsent.count + unresolvedPresent.count + unresolvedEmpty.count + unresolvedMetadata.count
            == evidence.unmappedRuleCount + ordinaryAbsent.count + presentBounds.count + empty.count + metadata.count)
    }
}
