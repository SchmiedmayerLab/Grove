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

struct ExtensionRootInvariantTests {
    @Test
    func rootPredicatesRetainExactProfileIdentityAndUnresolvedRemainder() throws {
        let profiles = GeneratedProfileValidation.inheritedExtensionRootProfiles
        #expect(profiles.count == 33)
        #expect(profiles.values.reduce(0) { $0 + $1.unmappedRuleIDs.count } == 2435)
        #expect(profiles.values.reduce(0) { $0 + $1.unresolvedReferenceCount } == 724)
        var elementFingerprints: Set<String> = []
        for (identity, profile) in profiles {
            #expect(profile.checks.map(\.id) == [1941, 1942])
            #expect(profile.checks.map(\.predicate) == [.element, .extensionXOR])
            let url: LosslessJSONValue = .string(identity[1])
            let child: LosslessJSONValue = .object(["url": .string("https://example.org/child"), "valueCode": .string("yes")])
            let variants: [([String: LosslessJSONValue], [Bool])] = [
                (["url": url, "valueCode": .string("yes")], [true, true]),
                (["url": url], [true, false]),
                (["id": .string("only")], [false, false]),
                (["url": url, "extension": .array([child])], [true, true]),
                (["url": url, "extension": .array([child]), "valueCode": .string("yes")], [true, false]),
                (["url": url, "_valueCode": .object(["extension": .array([child])])], [true, true]),
                ([:], [false, false])
            ]
            for (root, expected) in variants {
                // These controls assert the two base predicates, even when a derived profile restricts the choice.
                let result = try #require(StructuralRuleEvaluator.evaluateExtension(.object(root), profileIdentity: identity))
                #expect(result.identity == identity)
                #expect(result.inventorySHA256 == GeneratedProfileValidation.coverageSHA256)
                #expect(result.invariantFindings.map(\.passed) == expected)
                #expect(result.invariantFindings.map(\.occurrenceIndices) == [[], []])
                #expect(result.unresolvedRuleIDs == profile.unmappedRuleIDs)
                #expect(result.executedRuleCount == 2)
                #expect(result.outcome == (expected.allSatisfy { $0 } ? .indeterminate : .invalid))
                #expect(!result.complete)
                elementFingerprints.insert(try #require(result.invariantFindings.first).rule.fingerprint)
            }
        }
        #expect(elementFingerprints.count == 33)
    }

    @Test
    func directSnapshotEntryReusesExtensionRootEvidence() throws {
        let identity = try #require(GeneratedProfileValidation.inheritedExtensionRootProfiles.keys.min { $0[1] < $1[1] })
        let root: LosslessJSONValue = .object(["url": .string(identity[1]), "valueCode": .string("yes")])
        let expected = try #require(StructuralRuleEvaluator.evaluateExtension(root, profileIdentity: identity))
        #expect(StructuralRuleEvaluator.evaluate(root, profileIdentity: identity) == expected)
    }

    @Test
    func malformedUnsupportedAndUnknownProfileRemainUnresolved() throws {
        let identity = try #require(GeneratedProfileValidation.inheritedExtensionRootProfiles.keys.min { $0[1] < $1[1] })
        let profile = try #require(GeneratedProfileValidation.inheritedExtensionRootProfiles[identity])
        let url: LosslessJSONValue = .string(identity[1])
        let malformed: [[String: LosslessJSONValue]] = [
            ["url": url, "valueCode": .string("yes"), "valueString": .string("both")],
            ["url": url, "_valueCode": .array([.object(["id": .string("wrong")])])],
            ["url": url, "valueUnknown": .string("unknown")],
            ["url": url, "valueBase64Binary": .string("YQ==")],
            ["url": url, "extension": .array([.null])],
            ["url": url, "extension": .array(Array(repeating: .object(["url": url]), count: 4097))]
        ]
        for root in malformed {
            let result = try #require(StructuralRuleEvaluator.evaluateExtension(.object(root), profileIdentity: identity))
            #expect(result.invariantFindings.isEmpty)
            #expect(Set(result.unresolvedRuleIDs) == Set(profile.unmappedRuleIDs + profile.checks.map(\.id)))
            #expect(result.outcome == .indeterminate)
            #expect(!result.complete)
        }
        let valid: LosslessJSONValue = .object(["url": url, "valueCode": .string("yes")])
        #expect(StructuralRuleEvaluator.evaluateExtension(valid, profileIdentity: [identity[0], identity[1], "unverified"]) == nil)
        #expect(StructuralRuleEvaluator.evaluateExtension(.array([valid]), profileIdentity: identity) == nil)
        #expect(StructuralRuleEvaluator.evaluateExtension(.object(["resourceType": .string("Extension")]), profileIdentity: identity) == nil)
        #expect(StructuralRuleEvaluator.evaluateExtension(.object(["modifierExtension": .array([valid])]), profileIdentity: identity) == nil)
    }
}
