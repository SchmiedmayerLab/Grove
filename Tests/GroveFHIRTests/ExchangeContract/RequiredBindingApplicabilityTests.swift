//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRContract
import Testing

struct RequiredBindingApplicabilityTests {
    private static let bundle = ["org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle", "0.10.0"]
    private static let device = ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-application-device", "0.10.0"]
    private static let provenance = ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-conversion-provenance", "0.10.0"]
    private static let observation = ["org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate", "0.10.0"]

    private func evidence(_ raw: String, _ identity: [String]) throws -> RequiredBindingProfileEvidence {
        let value = try LosslessJSONValue(parsing: Data(raw.utf8))
        return try #require(RequiredBindingEvaluator.evaluate(value, profileIdentity: identity))
    }
    private func memberships(_ proof: RequiredBindingProfileEvidence, _ id: Int) -> [RequiredBindingProfileEvidence.Membership] {
        proof.findings.first { $0.ruleID == id }?.occurrences.map(\.membership) ?? []
    }

    @Test
    func bundleIdentifierUseOptionalAndExactLiteralMembership() throws {
        let absent = try evidence(#"{"resourceType":"Bundle"}"#, Self.bundle)
        #expect(absent.notApplicableRuleIDs.contains(16750))
        let present = try evidence(#"{"resourceType":"Bundle","identifier":{"system":"urn:test","value":"id","use":"official"}}"#, Self.bundle)
        #expect(memberships(present, 16750) == [.member])
        let wrong = try evidence(#"{"resourceType":"Bundle","identifier":{"use":"foreign"}}"#, Self.bundle)
        #expect(memberships(wrong, 16750) == [.nonmember])
        for raw in [
            #"{"resourceType":"Bundle","identifier":null}"#,
            #"{"resourceType":"Bundle","_identifier":{}}"#,
            #"{"resourceType":"Bundle","identifier":{"use":null}}"#,
            #"{"resourceType":"Bundle","identifier":{"_use":{"id":"x"}}}"#
        ] {
            let result = try evidence(raw, Self.bundle)
            #expect(result.unresolvedRuleIDs.contains(16750))
            #expect(!result.notApplicableRuleIDs.contains(16750))
        }
    }

    @Test
    func deviceArrayAndExactApplicationNameSliceRetainIndices() throws {
        let raw = """
            {"resourceType":"Device","udiCarrier":[{"entryType":"barcode"},{"entryType":"foreign"}],
            "deviceName":[{"name":"A","type":"manufacturer-name"},{"name":"B","type":"user-friendly-name"}]}
            """
        let result = try evidence(raw, Self.device)
        #expect(memberships(result, 2978) == [.member, .nonmember])
        #expect(memberships(result, 3056) == [.member, .member])
        let slice = try #require(result.findings.first { $0.ruleID == 3091 })
        #expect(slice.occurrences.map(\.index) == [1])
        #expect(slice.occurrences.map(\.membership) == [.member])
        let absent = try evidence(#"{"resourceType":"Device"}"#, Self.device)
        #expect(absent.notApplicableRuleIDs.contains(2978))
        #expect(absent.unresolvedRuleIDs.contains(3056))
        #expect(absent.unresolvedRuleIDs.contains(3091))
        let wrong = try evidence(#"{"resourceType":"Device","deviceName":[{"type":"foreign"},{"_type":{"id":"x"}}]}"#, Self.device)
        #expect(memberships(wrong, 3056) == [.nonmember])
        #expect(wrong.unresolvedRuleIDs.contains(3091))
    }

    @Test
    func provenanceCoreArrayAndNestedIdentifierUseFailureOnly() throws {
        let raw = """
            {"resourceType":"Provenance","entity":[{"role":"source",
            "what":{"identifier":{"system":"urn:test","value":"id","use":"foreign"}}}]}
            """
        let result = try evidence(raw, Self.provenance)
        #expect(memberships(result, 1694) == [.member])
        #expect(memberships(result, 1748) == [.nonmember])
        let written = try LosslessJSONValue(parsing: Data(raw.utf8))
        let root = try #require(written.object)
        let profileIndex = try #require(GeneratedProfileValidation.requiredBindingProfiles[Self.provenance])
        let fields = GeneratedProfileValidation.requiredBindingProfileShapes[profileIndex].fields
        var failures: [AdmissionFailure] = []
        var remaining = 4096
        try RequiredBindingEvaluator.collectFailuresThrowing(root, fields: fields, skipping: [], remaining: &remaining, into: &failures)
        #expect(failures.contains(.init(ruleID: 1748, location: "Provenance.entity[0].what.identifier.use", kind: .binding)))
        let singleton = try evidence(#"{"resourceType":"Provenance","entity":{"role":"source"}}"#, Self.provenance)
        #expect(singleton.unresolvedRuleIDs.contains(1694))
        let optional = try evidence("""
            {"resourceType":"Provenance","entity":[{"role":"source",
            "what":{"identifier":{"system":"urn:test","value":"id"}}}]}
            """, Self.provenance)
        #expect(optional.notApplicableRuleIDs.contains(1748))
        let field = try #require(fields.map { GeneratedProfileValidation.requiredBindingFields[$0] }.first { $0.ruleID == 1748 })
        let table = GeneratedProfileValidation.requiredBindingTables[field.table]
        var budget = 0
        var identifiers: RequiredBindingEvaluator.IdentifierUseCollection?
        let exhausted = field.evidence(in: root, table: table, remaining: &budget, identifiers: &identifiers)
        #expect(exhausted.unresolved && exhausted.values.isEmpty)
    }

    @Test
    func bundleIdentifierUseNeedsWholeModifierContext() throws {
        try checkIdentifierUseModifierContext(identity: Self.bundle, ruleID: 16750, sibling: "entry") { identifier in
            ["resourceType": .string("Bundle"), "identifier": .object(identifier)]
        }
    }

    @Test
    func provenanceIdentifierUseNeedsWholeModifierContext() throws {
        try checkIdentifierUseModifierContext(identity: Self.provenance, ruleID: 1748, sibling: "agent") { identifier in
            let entity: LosslessJSONValue = .object(["role": .string("source"), "what": .object(["identifier": .object(identifier)])])
            return ["resourceType": .string("Provenance"), "entity": .array([entity])]
        }
    }

    private func checkIdentifierUseModifierContext(
        identity: [String],
        ruleID: Int,
        sibling: String,
        resource: (RequiredBindingEvaluator.Object) -> RequiredBindingEvaluator.Object
    ) throws {
        let unknown: LosslessJSONValue = .array([.object(["modifierExtension": .array([.object(["url": .string("urn:unknown")])])])])
        let exhausted: LosslessJSONValue = .array(Array(repeating: .object(["id": .string("x")]), count: 4096))
        let identifier: RequiredBindingEvaluator.Object = ["system": .string("urn:test"), "value": .string("id")]
        let clean: LosslessJSONValue = .object(resource(identifier))
        #expect(StructuralRuleEvaluator.modifierContextIsKnown(clean))
        let cleanEvidence = try #require(RequiredBindingEvaluator.evaluate(clean, profileIdentity: identity))
        #expect(cleanEvidence.notApplicableRuleIDs.contains(ruleID))
        for context in [unknown, exhausted] {
            var root = resource(identifier)
            root[sibling] = context
            let written: LosslessJSONValue = .object(root)
            #expect(!StructuralRuleEvaluator.modifierContextIsKnown(written))
            let absent = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: identity))
            #expect(absent.unresolvedRuleIDs.contains(ruleID))
            #expect(!absent.notApplicableRuleIDs.contains(ruleID))
            for code in ["official", "foreign"] {
                var presentIdentifier = identifier
                presentIdentifier["use"] = .string(code)
                var presentRoot = resource(presentIdentifier)
                presentRoot[sibling] = context
                let proof = try #require(RequiredBindingEvaluator.evaluate(.object(presentRoot), profileIdentity: identity))
                #expect(memberships(proof, ruleID) == [code == "official" ? .member : .nonmember])
                #expect(!proof.notApplicableRuleIDs.contains(ruleID))
            }
        }
    }

    @Test
    func competentOptionalAbsenceDoesNotAcceptMalformedCompanionOrModifier() throws {
        let absent = try evidence(#"{"resourceType":"Observation"}"#, Self.observation)
        #expect(absent.notApplicableRuleIDs.contains(1176))
        #expect(absent.notApplicableRuleIDs.contains(1326))
        for raw in [
            #"{"resourceType":"Observation","dataAbsentReason":null,"component":null}"#,
            #"{"resourceType":"Observation","_dataAbsentReason":{},"_component":{}}"#
        ] {
            let result = try evidence(raw, Self.observation)
            #expect(result.unresolvedRuleIDs.contains(1176))
            #expect(result.unresolvedRuleIDs.contains(1326))
        }
        let present = try evidence(
            #"{"resourceType":"Observation","component":[{"code":{"coding":[{"system":"http://loinc.org","code":"1234"}]}}]}"#,
            Self.observation
        )
        #expect(present.notApplicableRuleIDs.contains(1326))
        let modifier = try LosslessJSONValue(parsing: Data(#"{"resourceType":"Observation","modifierExtension":null}"#.utf8))
        #expect(RequiredBindingEvaluator.evaluate(modifier, profileIdentity: Self.observation) == nil)
        #expect(!GeneratedProfileValidation.nativeAdmissionQualified)
    }
}
