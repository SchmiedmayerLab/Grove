//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing

@testable import GroveFHIRContract

struct IdentifierSliceStructuralTests {
    private static var fixture: URL? {
        ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"].map {
            URL(fileURLWithPath: $0).appendingPathComponent(
                "cache/org.grovealliance.fhir.mobile#0.10.0/package/examples/Observation-GroveMobileWriterRecordIdentityExample.json"
            )
        }
    }

    private let mobile = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]
    private let sourceRecordRules: Set<Int> = [791, 792, 796, 810, 816, 817, 819, 823, 829, 834, 839]

    private func evaluate(_ json: String) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: Data(json.utf8)), profileIdentity: mobile))
    }

    @Test
    func absentSliceFailsMinimumAndChildObligationsAreNotApplicable() throws {
        let result = try evaluate(#"{"resourceType":"Observation"}"#)
        let minimum = try #require(result.findings.first { $0.rule.id == 792 })
        let maximum = try #require(result.findings.first { $0.rule.id == 791 })
        #expect(!minimum.passed && minimum.occurrenceCount == 0)
        #expect(maximum.passed && maximum.occurrenceCount == 0)
        #expect(minimum.selectedOccurrenceIndices.isEmpty)
        #expect(sourceRecordRules.subtracting([791, 792]).isSubset(of: Set(result.notApplicableRuleIDs)))
    }

    @Test
    func compatibleCodingsPreservePhysicalSliceAndChildIndices() throws {
        let result = try evaluate(
            #"""
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}]}},
              {"type":{"coding":[{"system":"http://loinc.org","code":"other","display":"Extra"},
                {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record","userSelected":true}],"text":"Recorded"},
                "system":"https://example.org/identifier","value":"one"},
              {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},
                "value":"two"}]}
            """#
        )
        let maximum = try #require(result.findings.first { $0.rule.id == 791 })
        let minimum = try #require(result.findings.first { $0.rule.id == 792 })
        #expect(!maximum.passed && maximum.occurrenceCount == 2)
        #expect(minimum.passed && minimum.selectedOccurrenceIndices == [1, 2])
        #expect(maximum.selectedOccurrenceIndices == [1, 2])
        for rule in sourceRecordRules.subtracting([791, 792]) {
            let findings = result.findings.filter { $0.rule.id == rule }
            #expect(findings.map(\.parentIndices) == [[1], [2]])
            #expect(findings.map(\.passed) == [true, true])
        }
    }

    @Test
    func selectedRootAndMalformedChildRemainSeparate() throws {
        let result = try evaluate(
            #"""
            {"resourceType":"Observation","identifier":[{"type":{"coding":[
              {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]},
              "system":["https://example.org/identifier"],"value":"one"}]}
            """#
        )
        #expect(result.findings.first { $0.rule.id == 791 }?.passed == true)
        #expect(result.findings.first { $0.rule.id == 792 }?.passed == true)
        #expect(result.findings.first { $0.rule.id == 819 }?.passed == true)
        #expect(result.unresolvedRuleIDs.contains(823))
        #expect(!result.findings.contains { $0.rule.id == 823 })
        #expect(result.findings.first { $0.rule.id == 829 }?.parentIndices == [0])
    }

    @Test
    func ambiguousSiblingOrUnsupportedDiscriminatorDefersEntireCollection() throws {
        let valid = #"{"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]}}"#
        for extra in [
            #"""
            {"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"},
              {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}]}}
            """#,
            #"{"type":{"coding":[{"system":"bad uri","code":"source-record"}]}}"#,
            #"{"type":{"coding":[{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record","_code":{"id":"uncertain"}}]}}"#,
            #"{"type":{"coding":[null]}}"#
        ] {
            let result = try evaluate("""
                {"resourceType":"Observation","identifier":[\(valid),\(extra)]}
                """)
            #expect(sourceRecordRules.isSubset(of: Set(result.unresolvedRuleIDs)))
            #expect(!result.findings.contains { sourceRecordRules.contains($0.rule.id) })
        }
    }

    // Retain the per-pattern reference loop to check the shared discriminator through the structural controls.
    private func referenceMatches(
        _ concept: [String: LosslessJSONValue], bindings: [Int], remaining: inout Int
    ) -> Set<Int>? { // swiftlint:disable:this discouraged_optional_collection
        guard let codings = concept["coding"]?.array, !codings.isEmpty else {
            return nil
        }
        var matches = Set<Int>()
        for value in codings {
            guard let coding = value.object, let system = coding["system"]?.string,
                  InheritedInvariantEvaluator.literalAbsoluteURL(system), bindings.count <= remaining else {
                return nil
            }
            remaining -= bindings.count
            var single = concept
            single["coding"] = .array([value])
            for binding in bindings {
                guard let pattern = GeneratedProfileValidation.requiredBindingFields[binding].identifierSlice else {
                    return nil
                }
                switch RequiredBindingEvaluator.literalConceptSelection(.object(single), system: pattern.system, code: pattern.code) {
                case .member: matches.insert(binding)
                case .nonmember: continue
                case .unresolved: return nil
                }
            }
        }
        return matches
    }

    private func referenceIndices(
        _ root: [String: LosslessJSONValue], bindings: [Int], remaining: inout Int
    ) -> [Int: [Int]]? { // swiftlint:disable:this discouraged_optional_collection
        let member = StructuralRuleEvaluator.Member(name: "identifier", repeating: true, wireKind: .object)
        guard !bindings.isEmpty, case .known(let values) = member.occurrences(in: root, remaining: &remaining) else {
            return nil
        }
        var selected: [Int: [Int]] = [:]
        for binding in bindings {
            guard selected.updateValue([], forKey: binding) == nil else {
                return nil
            }
        }
        for (index, value) in values.enumerated() {
            guard let concept = value.object?["type"]?.object,
                  let matches = referenceMatches(concept, bindings: bindings, remaining: &remaining), matches.count <= 1 else {
                return nil
            }
            if let binding = matches.first { selected[binding, default: []].append(index) }
        }
        return selected
    }

    private func sliceProfile(fields: [Int], bindings: [Int]) -> StructuralRuleEvaluator.NestedProfile {
        .init(
            fields: fields,
            effectiveRuleCount: 0,
            unmappedRuleCount: 0,
            unresolvedReferenceCount: 0,
            requiredImposedProfiles: [],
            unresolvedProfileReferenceIDs: [],
            identifierSliceBindings: bindings
        )
    }

    private func checkBounds(
        _ root: [String: LosslessJSONValue], profile: StructuralRuleEvaluator.NestedProfile, canonical: String, budget: Int
    ) throws {
        var referenceRemaining = budget
        let selected = referenceIndices(root, bindings: profile.identifierSliceBindings, remaining: &referenceRemaining)
        var expected: [StructuralProfileEvidence.Finding] = []
        var unresolved: [Int] = []
        for index in profile.fields {
            let field = GeneratedProfileValidation.nestedStructuralFields[index]
            let binding = try #require(field.identifierSliceBindingField)
            guard let indices = selected?[binding] else {
                unresolved += field.checks.map(\.id)
                continue
            }
            for rule in field.checks {
                var outcome = try #require(StructuralRuleEvaluator.evaluateBound(rule, count: indices.count, literalShape: true))
                outcome.selectedOccurrenceIndices = indices
                expected.append(outcome.evidence(canonicalProfile: canonical))
            }
        }

        var remaining = budget
        let evidence = StructuralRuleEvaluator.collectNestedEvidence(profile, root: root, remaining: &remaining, canonicalProfile: canonical)
        #expect(evidence.findings == expected)
        #expect(evidence.unresolved == unresolved)
        #expect(evidence.notApplicable.isEmpty)
        #expect(remaining == referenceRemaining)

        remaining = budget
        var failures: [AdmissionFailure] = []
        StructuralRuleEvaluator.collectFailures(
            root, fields: ([], StructuralRuleEvaluator.nestedSelection([profile])), skipping: [], remaining: &remaining, into: &failures
        )
        #expect(failures == expected.filter { !$0.passed }.map {
            AdmissionFailure(ruleID: $0.rule.id, location: "Observation.identifier", kind: .structural)
        })
        #expect(remaining == referenceRemaining)
    }

    @Test
    func generatedSliceBoundsAndDiagnosticsMatchRepeatedReference() throws {
        let nested = try #require(GeneratedProfileValidation.nestedStructuralProfiles[mobile])
        let canonical = try #require(GeneratedProfileValidation.structuralProfiles[mobile]).canonicalIdentity
        let bounds = nested.fields.filter {
            let field = GeneratedProfileValidation.nestedStructuralFields[$0]
            return field.identifierSliceBindingField != nil && field.parents.isEmpty
        }
        let bindings = nested.identifierSliceBindings
        #expect(bindings.count == 3)
        #expect(bounds.count == bindings.count)

        let record = #"{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}"#
        let output = #"{"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-output"}"#
        let other = #"{"system":"http://loinc.org","code":"other","display":"Extra","userSelected":false}"#
        let malformed = [
            #"{"system":"http://loinc.org","code":"other","_code":{"id":"metadata"}}"#,
            #"{"system":"http://loinc.org"}"#,
            #"{"system":"http://loinc.org","code":" invalid"}"#,
            #"{"system":"bad uri","code":"other"}"#,
            #"{"system":"urn:iso:std:iso:11073:10101","code":"other"}"#,
            "null"
        ]
        let valid = "{\"type\":{\"coding\":[\(record)]}}"
        let cases: [String?] = [
            nil, "[]", "[\(valid)]", "[\(valid),\(valid)]",
            "[{\"type\":{\"text\":\"Recorded\",\"coding\":[\(other),\(record),\(record)]}}]",
            "[{\"type\":{\"coding\":[\(record),\(output)]}}]",
            "[{\"type\":{\"coding\":[\(other)]}}]",
            "[{\"type\":{\"coding\":[\(record)],\"text\":\"\"}}]",
            "[{\"type\":{\"coding\":[]}}]"
        ] + malformed.map { "[\(valid),{\"type\":{\"coding\":[\(record),\($0)]}}]" }
        for identifiers in cases {
            let member = identifiers.map { ",\"identifier\":\($0)" } ?? ""
            let root = try #require(LosslessJSONValue(parsing: Data("{\"resourceType\":\"Observation\"\(member)}".utf8)).object)
            for selectors in [[], Array(bindings.prefix(1)), bindings, Array(bindings.reversed())] {
                let profile = sliceProfile(fields: bounds, bindings: selectors)
                for budget in 0...13 {
                    try checkBounds(root, profile: profile, canonical: canonical, budget: budget)
                }
            }
        }
    }

    @Test
    func singleSelectorChildPatternPreservesBudgetAndOccurrenceIndices() throws {
        let root = try #require(LosslessJSONValue(parsing: Data(#"""
            {"resourceType":"Observation","identifier":[{"type":{"coding":[
                {"system":"http://loinc.org","code":"other"},
                {"system":"https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role","code":"source-record"}]}}]}
            """#.utf8)).object)
        let nested = try #require(GeneratedProfileValidation.nestedStructuralProfiles[mobile])
        let canonical = try #require(GeneratedProfileValidation.structuralProfiles[mobile]).canonicalIdentity
        let index = try #require(nested.fields.first {
            GeneratedProfileValidation.nestedStructuralFields[$0].checks.contains { $0.id == 819 }
        })
        let field = GeneratedProfileValidation.nestedStructuralFields[index]
        let binding = try #require(field.identifierSliceBindingField)
        let profile = sliceProfile(fields: [index], bindings: [binding])
        for budget in 0...7 {
            var remaining = budget
            let evidence = StructuralRuleEvaluator.collectNestedEvidence(profile, root: root, remaining: &remaining, canonicalProfile: canonical)
            #expect(remaining == max(0, budget - 6))
            if budget < 6 {
                #expect(evidence.findings.isEmpty)
                #expect(evidence.unresolved == field.checks.map(\.id))
            } else {
                #expect(evidence.findings.map(\.rule.id) == field.checks.map(\.id))
                #expect(evidence.findings.allSatisfy { $0.passed && $0.occurrenceCount == 1 && $0.parentIndices == [0] })
                #expect(evidence.unresolved.isEmpty)
            }
            #expect(evidence.notApplicable.isEmpty)
            var failureRemaining = budget
            var failures: [AdmissionFailure] = []
            StructuralRuleEvaluator.collectFailures(
                root, fields: ([], StructuralRuleEvaluator.nestedSelection([profile])), skipping: [], remaining: &failureRemaining, into: &failures
            )
            #expect(failures.isEmpty)
            #expect(failureRemaining == remaining)
        }
    }

    @Test(.enabled(
        if: IdentifierSliceStructuralTests.fixture.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
        "Requires the pinned guide package example"
    ))
    func exactWriterRecordProvesNamedSourceRecordObligations() throws {
        let bytes = try Data(contentsOf: #require(Self.fixture))
        #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            == "285451359d50f138699e9a7183b9526809008e1c4c5301efb73fd8e779ea49a4")
        let result = try #require(StructuralRuleEvaluator.evaluate(LosslessJSONValue(parsing: bytes), profileIdentity: mobile))
        let findings = result.findings.filter { sourceRecordRules.contains($0.rule.id) }
        #expect(Set(findings.map(\.rule.id)) == sourceRecordRules)
        #expect(findings.allSatisfy { $0.passed })
        #expect(findings.first { $0.rule.id == 791 }?.selectedOccurrenceIndices == [0])
        #expect(findings.first { $0.rule.id == 819 }?.parentIndices == [0])
    }
}
