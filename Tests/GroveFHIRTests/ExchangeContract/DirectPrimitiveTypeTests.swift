//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Testing

@testable import GroveFHIRContract

struct DirectPrimitiveTypeTests {
    private typealias Object = [String: LosslessJSONValue]
    private static let document = [
        "org.grovealliance.fhir.clinical-records#0.10.0",
        "https://grovealliance.org/fhir/clinical-records/StructureDefinition/grove-clinical-record-document", "0.10.0"
    ]
    private static let questionnaire = [
        "org.grovealliance.fhir.questionnaire#0.10.0",
        "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire", "0.10.0"
    ]
    private static let bundle = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/Bundle", "4.0.1"]

    private func field(_ identity: [String], _ id: Int) throws -> StructuralRuleEvaluator.Field {
        let profile = try #require(GeneratedProfileValidation.nestedStructuralProfiles[identity])
        let index = try #require(profile.fields.first { index in
            GeneratedProfileValidation.nestedStructuralFields[index].checks.contains { $0.id == id }
        })
        #expect(index >= 531)
        let descriptor = GeneratedProfileValidation.nestedStructuralFields[index]
        #expect(descriptor.parents.isEmpty)
        #expect(descriptor.checks.count == 1)
        return descriptor
    }

    private func evaluate(
        _ field: StructuralRuleEvaluator.Field, _ root: Object, budget: Int = 4096, detailed: Bool = true
    ) -> StructuralRuleEvaluator.NestedResolution {
        var remaining = budget
        return StructuralRuleEvaluator.evaluateNested(field, root: root, remaining: &remaining, detailed: detailed)
    }

    private func outcomes(_ result: StructuralRuleEvaluator.NestedResolution) throws -> [StructuralRuleEvaluator.FieldOutcome] {
        if case .findings(let findings) = result {
            return findings
        }
        Issue.record("Expected a complete primitive occurrence")
        return []
    }

    @Test
    func exactDirectTypeAndUnsupportedLexicalValues() throws {
        let code = try field(Self.document, 232)
        let string = try field(Self.document, 353)
        let markdown = try field(Self.questionnaire, 19556)
        let unsigned = try field(Self.bundle, 16801)
        for (descriptor, value) in [
            (code, LosslessJSONValue.string("current")),
            (string, .string("with spaces")),
            (markdown, .string("# Title\nText")),
            (unsigned, .number("42"))
        ] {
            let root = [descriptor.name: value]
            let validRows = try outcomes(evaluate(descriptor, root))
            let outcome = try #require(validRows.first)
            #expect(outcome.passed)
            #expect(outcome.occurrenceCount == 1)
            #expect(outcome.parents.indices.isEmpty)
            let fastValid = try outcomes(evaluate(descriptor, root, detailed: false))
            #expect(fastValid.isEmpty)
            let invalidRows = try outcomes(evaluate(descriptor, [descriptor.name: .boolean(true)], detailed: false))
            let invalid = try #require(invalidRows.first)
            #expect(!invalid.passed)
            #expect(invalid.failures == [0])
        }
        for (descriptor, value) in [
            (code, LosslessJSONValue.string("two words")),
            (code, .string("é")),
            (string, .string("\u{00A0}")),
            (unsigned, .number("2147483648")),
            (unsigned, .number("-1"))
        ] {
            if case .unresolved = evaluate(descriptor, [descriptor.name: value]) {} else {
                Issue.record("Unsupported lexical representation supplied proof")
            }
        }
        let bundleProfile = try #require(GeneratedProfileValidation.nestedStructuralProfiles[Self.bundle])
        let bundleRules = bundleProfile.fields.flatMap { GeneratedProfileValidation.nestedStructuralFields[$0].checks.map(\.id) }
        #expect(!bundleRules.contains(16795)) // Bundle.timestamp uses instant, outside this append.
    }

    @Test
    func pairedRepeatingAndMetadataOnlyOccurrences() throws {
        let descriptor = try field(Self.questionnaire, 19514)
        let validExtension: LosslessJSONValue = .object(["url": .string("https://example.org/extension"), "valueString": .string("value")])
        let metadata: LosslessJSONValue = .object(["extension": .array([validExtension])])
        let paired: Object = ["subjectType": .array([.null, .string("Patient")]), "_subjectType": .array([metadata, .null])]
        let pairRows = try outcomes(evaluate(descriptor, paired))
        let pair = try #require(pairRows.first)
        #expect(pair.passed && pair.occurrenceCount == 2)
        #expect(pair.parents.indices.isEmpty)
        let wrong: Object = ["resourceType": .string("Questionnaire"), "subjectType": .array([.string("Patient"), .boolean(true)])]
        let failingRows = try outcomes(evaluate(descriptor, wrong))
        let failing = try #require(failingRows.first)
        #expect(!failing.passed && failing.failures == [1])
        let profile = try #require(GeneratedProfileValidation.nestedStructuralProfiles[Self.questionnaire])
        var remaining = 4096
        var failures: [AdmissionFailure] = []
        StructuralRuleEvaluator.collectFailures(
            wrong, fields: ([], StructuralRuleEvaluator.nestedSelection([profile])), skipping: [], remaining: &remaining, into: &failures
        )
        #expect(failures.contains(.init(ruleID: 19514, location: "Questionnaire.subjectType[1]", kind: .structural)))
        let singleton = try field(Self.document, 353)
        let metadataRows = try outcomes(evaluate(singleton, ["_description": metadata]))
        let extensionOnly = try #require(metadataRows.first)
        #expect(extensionOnly.passed && extensionOnly.occurrenceCount == 1)
        let ambiguous: [Object] = [
            ["subjectType": .array([.string("Patient")]), "_subjectType": .array([metadata, .null])],
            ["subjectType": .string("Patient")], ["subjectType": .array([.null])], ["subjectType": .array([])],
            ["subjectType": .array([.boolean(true)]), "modifierExtension": .null]
        ]
        for root in ambiguous {
            if case .unresolved = evaluate(descriptor, root) {} else { Issue.record("Ambiguous occurrence supplied proof") }
        }
        let invalidSingletons: [Object] = [
            ["_description": .object(["id": .string("only-id")])],
            ["_description": .object(["extension": .array([validExtension]), "modifierExtension": .null])],
            ["description": .array([.string("wrong shape")])], ["description": .null]
        ]
        for root in invalidSingletons {
            if case .unresolved = evaluate(singleton, root) {} else { Issue.record("Unproved singleton or companion supplied proof") }
        }
        if case .unresolved = evaluate(descriptor, paired, budget: 1) {} else { Issue.record("Insufficient budget supplied proof") }
        if case .unresolved = evaluate(singleton, ["description": .string("present")], budget: 0) {} else {
            Issue.record("Exhausted budget supplied proof")
        }
        if case .notApplicable = evaluate(singleton, [:]) {} else { Issue.record("Absent field supplied a finding") }
    }

    @Test
    func generatedFailureOnlyPlanAndDetailedAccountingUseSameDirectRule() throws {
        let identity = Self.document
        let application = try #require(GeneratedProfileValidation.clinicalAdmissionApplications.first { $0.identity == identity })
        #expect(application.nested.contains(232))
        #expect(!application.unresolved.contains(232))
        let plan = try #require(ProfileAdmissionEvaluator.makePlan(
            applications: [application], resourceType: "DocumentReference", inventoryCoverage: GeneratedProfileValidation.coverageSHA256
        ))
        let wrong: Object = ["resourceType": .string("DocumentReference"), "status": .boolean(true)]
        let evidence = try #require(StructuralRuleEvaluator.evaluate(.object(wrong), profileIdentity: identity))
        let failure = try #require(evidence.findings.first { $0.rule.id == 232 })
        #expect(!failure.passed && failure.failedOccurrenceIndices == [0] && failure.parentIndices.isEmpty)
        let canonical = try #require(GeneratedProfileValidation.structuralProfiles[identity]).canonicalIdentity
        let descriptor = try field(identity, 232)
        let rule = try #require(descriptor.checks.first)
        #expect(failure.rule == rule.identity(canonicalProfile: canonical))
        var remaining = 4096
        let fast = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(wrong, plan: plan, skipping: [], remaining: &remaining)
        #expect(fast.failures.contains(.init(ruleID: 232, location: "DocumentReference.status", kind: .structural)))
        let valid: Object = ["resourceType": .string("DocumentReference"), "status": .string("current")]
        let passed = try #require(StructuralRuleEvaluator.evaluate(.object(valid), profileIdentity: identity))
        #expect(passed.findings.contains { $0.rule.id == 232 && $0.passed })
        let absent = try #require(StructuralRuleEvaluator.evaluate(.object(["resourceType": .string("DocumentReference")]), profileIdentity: identity))
        #expect(absent.notApplicableRuleIDs.contains(232))
        #expect(!passed.unresolvedRuleIDs.contains(232))
        #expect(StructuralRuleEvaluator.evaluate(.object(valid), profileIdentity: Array(identity.dropLast()) + ["other"]) == nil)
        #expect(StructuralRuleEvaluator.evaluate(.object(wrong.merging(["modifierExtension": .null]) { _, new in new }), profileIdentity: identity) == nil)
        #expect(!WearableProfileValidator.admissionQualified)
    }
}
