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

/// Reuse the guide's authoritative positive and negative corpus when installed by FHIR Output Conformance.
@Suite(.enabled(
    if: FileManager.default.fileExists(
        atPath: groveFHIRRoot.appendingPathComponent("Conformance/corpora/mobile-profile-invariants/corpus.json").path
    ),
    "Requires the grove-fhir mobile profile invariant corpus"
)) struct MobileHeartRateInvariantCorpusTests {
    private var corpus: URL { groveFHIRRoot.appendingPathComponent("Conformance/corpora/mobile-profile-invariants") }
    @Test
    func controlDefersUnresolvedReferenceProfiles() throws {
        let result = WearableProfileValidator.validate(observationJSON: try Data(contentsOf: corpus.appendingPathComponent("control.json")))
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.reference-target" })
        #expect(!result.diagnostics.contains { $0.code == "profile.timezone-offset" || $0.code == "profile.required-terminology" })
    }
    @Test(arguments: [
        ("date-only-effective", "grove-mobile-effective-1"), ("date-only-period", "grove-mobile-effective-1"),
        ("text-only-code", "grove-mobile-code-system-1"), ("foreign-code-system", "grove-mobile-code-system-1"),
        ("foreign-body-site", "grove-mobile-body-site-1"), ("text-only-body-site", "grove-mobile-body-site-1"),
        ("foreign-method", "grove-mobile-method-1"), ("foreign-data-absent-reason", "profile.data-absent-reason-binding"),
        ("foreign-component-data-absent-reason", "profile.data-absent-reason-binding")
    ]) func rejectsCorpusMutation(file: String, code: String) throws {
        let bytes = try Data(contentsOf: corpus.appendingPathComponent(file + ".json"))
        let result = WearableProfileValidator.validate(observationJSON: bytes)
        #expect(result.outcome == .invalid, "\(file) \(result.diagnostics)")
        #expect(result.diagnostics.contains { $0.code == code })
    }

    @Test(arguments: [
        ("control", ""), ("text-only-code", "code"), ("foreign-code-system", "code"),
        ("foreign-body-site", "bodySite"), ("text-only-body-site", "bodySite"), ("foreign-method", "method")
    ]) func staticPlansUseTheAuthoritativeCorpus(file: String, rejectedField: String) throws {
        let bytes = try Data(contentsOf: corpus.appendingPathComponent(file + ".json"))
        let validation = WearableProfileValidator.validateWithStructuralRuleEvidence(observationJSON: bytes, requiredCodeSets: [:])
        let selected = try #require(validation.evidence?.profiles.first { $0.identity == GeneratedStaticMobileObservationInvariants.profile })
        for rule in GeneratedStaticMobileObservationInvariants.rules {
            let findings = selected.invariantFindings.filter { $0.rule.id == rule.id }
            #expect(findings.count == 1)
            #expect(findings.first?.passed == (rule.field != rejectedField))
            #expect(findings.first?.occurrenceIndices.isEmpty == true)
            #expect(!selected.unresolvedRuleIDs.contains(rule.id))
        }
        #expect(!selected.complete)
    }
}
