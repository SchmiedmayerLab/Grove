//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct IdentifierRootBoundsTests {
    private let attachment = [
        "org.grovealliance.fhir.clinical-records#0.10.0",
        "https://grovealliance.org/fhir/clinical-records/StructureDefinition/grove-clinical-record-attachment",
        "0.10.0"
    ]
    private let heartRate = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]

    private func written(_ members: String, type: String = "DocumentReference") throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data("{\"resourceType\":\"\(type)\"\(members)}".utf8))
    }

    private func bounds(_ identity: [String]) throws -> [Int: [Int]] {
        try #require(GeneratedProfileValidation.identifierRootBoundsProfiles[identity])
    }

    private func detailed(_ value: LosslessJSONValue, identity: [String]) throws -> [StructuralProfileEvidence.Finding] {
        let ids = try bounds(identity).values.flatMap { $0 }
        let evidence = try #require(StructuralRuleEvaluator.evaluate(value, profileIdentity: identity))
        #expect(!evidence.complete)
        return evidence.findings.filter { ids.contains($0.rule.id) }
    }

    private func admission(_ value: LosslessJSONValue, identity: [String], remaining: Int = 4096) throws -> [AdmissionFailure] {
        let fields = try bounds(identity)
        var budget = remaining
        var failures: [AdmissionFailure] = []
        InheritedInvariantEvaluator.collectFailures(
            try #require(value.object),
            fields: fields.keys.sorted(),
            opaque: [:],
            remaining: &budget,
            into: &failures,
            identifierBounds: fields
        )
        return failures.filter { $0.kind == .structural }
    }

    @Test
    func exactFiniteBoundsAndMissingRequiredCollection() throws {
        let identifiers = #", "identifier":[{"value":"a"},{"value":"b"},{"value":"c"},{"value":"d"}]"#
        for (members, count, failures) in [
            ("", 0, 1), (#", "identifier":[{"value":"a"}]"#, 1, 1),
            (#", "identifier":[{"value":"a"},{"value":"b"},{"value":"c"}]"#, 3, 0),
            (identifiers, 4, 1)
        ] {
            let value = try written(members)
            let findings = try detailed(value, identity: attachment)
            #expect(findings.count == 2)
            #expect(findings.allSatisfy { $0.occurrenceCount == count && $0.parentIndices.isEmpty && $0.failedOccurrenceIndices.isEmpty })
            #expect(findings.first { $0.rule.id == 59 }?.passed == (count >= 3))
            #expect(findings.first { $0.rule.id == 58 }?.passed == (count <= 3))
            let failed = findings.filter { !$0.passed }.map(\.rule.id)
            #expect(failed.count == failures)
            let rejected = try admission(value, identity: attachment)
            #expect(rejected.map(\.ruleID) == failed)
            #expect(rejected.allSatisfy { $0.location == "DocumentReference.identifier" })
        }
    }

    @Test
    func planIncludesExactResidualBounds() throws {
        let application = try #require(GeneratedProfileValidation.clinicalAdmissionApplications.first { $0.identity == attachment })
        let plan = try #require(ProfileAdmissionEvaluator.makePlan(
            applications: [application], resourceType: "DocumentReference", inventoryCoverage: GeneratedProfileValidation.coverageSHA256
        ))
        #expect(plan.identifierBounds == (try bounds(attachment)))
        let value = try written("")
        let expected = try admission(value, identity: attachment)
        let diagnostics = try ProfileAdmissionEvaluator.failures(written: value, identity: attachment, plans: [attachment: plan])
        #expect(expected.count == 1)
        #expect(expected.allSatisfy { failure in
            diagnostics.contains { $0.location == failure.location && $0.reason.contains("rule \(failure.ruleID) failed") }
        })
    }

    @Test
    func malformedAndModifierContextsDeferBounds() throws {
        for members in [
            #", "identifier":[]"#, #", "identifier":{}"#, #", "identifier":[null]"#,
            #", "identifier":[{"value":"a"},false]"#, #", "identifier":[{}]"#,
            #", "identifier":[{"value":false}]"#, #", "_identifier":{"id":"x"}"#,
            #", "identifier":[{"value":"a","unknown":"b"}]"#,
            #", "identifier":[{"value":"a"}],"meta":{"modifierExtension":null}"#
        ] {
            let value = try written(members)
            #expect(try detailed(value, identity: attachment).isEmpty)
            #expect(try admission(value, identity: attachment).isEmpty)
        }
        let topLevel = try written(#", "modifierExtension":null"#)
        #expect(StructuralRuleEvaluator.evaluate(topLevel, profileIdentity: attachment) == nil)
        #expect(try admission(topLevel, identity: attachment).isEmpty)
        let one = try written(#", "identifier":[{"value":"a"}]"#)
        #expect(try admission(one, identity: attachment, remaining: 1).isEmpty)
        #expect(try admission(try written(""), identity: attachment, remaining: 0).isEmpty)
        let oversized = Array(repeating: #"{"value":"x"}"#, count: 4097).joined(separator: ",")
        #expect(try detailed(try written(",\"identifier\":[\(oversized)]"), identity: attachment).isEmpty)
    }

    @Test
    func mixedSlicesUsePhysicalCountAndUnboundedMaximum() throws {
        let members = #"""
        , "identifier":[{"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},"value":"a"},
        {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}]},"value":"b"},
        {"system":"https://example.org/other","value":"c"}]
        """#
        let value = try written(members, type: "Observation")
        let findings = try detailed(value, identity: heartRate)
        #expect(findings.count == 2)
        #expect(findings.allSatisfy { $0.passed && $0.occurrenceCount == 3 && $0.selectedOccurrenceIndices.isEmpty })
        #expect(try admission(value, identity: heartRate).isEmpty)
        let missing = try written("", type: "Observation")
        let missingEvidence = try #require(StructuralRuleEvaluator.evaluate(missing, profileIdentity: heartRate))
        #expect(!missingEvidence.complete)
        let rootIDs = Set(try bounds(heartRate).values.flatMap { $0 })
        #expect(rootIDs == [738, 739])
        let empty = missingEvidence.findings.filter { rootIDs.contains($0.rule.id) }
        #expect(empty.count == 2)
        #expect(empty.first { $0.rule.id == 738 }?.passed == true)
        #expect(empty.first { $0.rule.id == 739 }?.passed == false)
        #expect(empty.allSatisfy { $0.occurrenceCount == 0 })
        let conditional = try conditionalOccurrenceEvidenceIDs(missingEvidence, excluding: [])
        #expect(rootIDs.isSubset(of: conditional))
        let excludingMin = try conditionalOccurrenceEvidenceIDs(missingEvidence, excluding: [739])
        #expect(excludingMin.contains(738))
        #expect(!excludingMin.contains(739))
        #expect(try admission(missing, identity: heartRate).map(\.ruleID) == [739])
    }
}
