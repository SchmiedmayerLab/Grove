//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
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


struct ClinicalCorpusAdmissionTests {
    private struct Manifest: Decodable {
        let nativeAdmissionQualified: Bool
        let cases: [Case]
    }

    private struct Case: Decodable {
        let id: String
        let inputSHA256: String
        let inputBytes: Int
        let resourceType: String
        let canonical: String
        let profileVersion: String
        let snapshotIdentity: [String]
        let retainedRuleID: Int?
        let expectedScoped: String
        let requiredLocation: String?
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // The corpus is materialized from its original signed Guide archives by the integration runner.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_CLINICAL_CORPUS_DIR"] != nil))
    func exactRetainedFiftyTwoCases() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["GROVE_CLINICAL_CORPUS_DIR"]))
        let bytes = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        try #require(digest(bytes) == "cbc6805fa12693e368e0e81cf6c5ad9d518d91e659c8855de1961cf04b9be8b9")
        let manifest = try JSONDecoder().decode(Manifest.self, from: bytes)
        try #require(manifest.cases.count == 52)
        try #require(!manifest.nativeAdmissionQualified)
        let checks = try #require(ClinicalAdmission.inspection(
            modes: GeneratedProfileValidation.clinicalProfileSelections,
            applications: GeneratedProfileValidation.clinicalAdmissionApplications,
            registrations: GeneratedProfileValidation.clinicalAdmissionRegistrations,
            coverage: GeneratedProfileValidation.clinicalAdmissionCoverageSHA256
        ))
        var eligible = 0
        for row in manifest.cases {
            let input = try Data(contentsOf: directory.appendingPathComponent(row.id + ".json"))
            try #require(input.count == row.inputBytes && digest(input) == row.inputSHA256)
            let written = try LosslessJSONValue(parsing: input)
            try #require(written.object?["resourceType"]?.string == row.resourceType)
            let selected = try checks.select(written)
            if row.expectedScoped == "unsupported" {
                #expect(selected == nil)
                continue
            }
            eligible += 1
            let selection = try #require(selected)
            #expect(selection.direct.map(\.canonical) == [row.canonical])
            #expect(selection.direct.map(\.version) == [row.profileVersion])
            let snapshot = row.snapshotIdentity
            try #require(snapshot.count == 3)
            #expect(selection.direct.map(\.inventoryKey) == [snapshot])
            let result = try checks.inspect(written, claims: [row.canonical], link: .notRequired)
            if let location = row.requiredLocation {
                #expect(result.outcome == .invalid)
                try #require(row.retainedRuleID == 261)
                let profile = try #require(GeneratedProfileValidation.structuralProfiles[snapshot])
                let field = try #require(profile.fields.map { GeneratedProfileValidation.structuralFields[$0] }.first { $0.member.name == "date" })
                let rule = try #require(field.checks.first { $0.predicate == .minimum(1) })
                #expect(result.diagnostics.contains {
                    $0.code == "profile.generated-structural" && $0.location == location && $0.reason.contains("rule \(rule.id) failed")
                })
            } else {
                #expect(result.outcome == .indeterminate)
            }
        }
        #expect(eligible == 6)
        #expect(!WearableProfileValidator.admissionQualified)
    }
}
