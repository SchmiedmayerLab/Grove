//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract


struct ClinicalAdmissionIntegrationTests {
    private func inspection() throws -> ClinicalInspection {
        try #require(ClinicalAdmission.inspection(
            modes: GeneratedProfileValidation.clinicalProfileSelections,
            applications: GeneratedProfileValidation.clinicalAdmissionApplications,
            registrations: GeneratedProfileValidation.clinicalAdmissionRegistrations,
            coverage: GeneratedProfileValidation.clinicalAdmissionCoverageSHA256
        ))
    }

    @Test
    func exactClinicalSelectionAndCompactFailures() throws {
        let checks = try inspection()
        for mode in GeneratedProfileValidation.clinicalProfileSelections {
            let claims = mode.direct.map(\.canonical)
            let input: [String: Any] = [
                "resourceType": "DocumentReference",
                "meta": ["profile": Array(claims.reversed())],
                "status": "Current",
                "content": [["attachment": ["contentType": "application/json"]]]
            ]
            let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: input))
            #expect(try checks.select(written) == mode)
            let result = try checks.inspect(written, claims: claims, link: .notRequired)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.filter { $0.location == "DocumentReference.status" && $0.code == "profile.generated-binding" }.count == 1)
            #expect(result.diagnostics.filter { $0.code == "clinical-record-payload-1" }.map(\.location) == ["DocumentReference.content[0].attachment"])
            #expect(!WearableProfileValidator.admissionQualified)
        }
    }

    @Test
    func selectedAttachmentUsesAllRegisteredPredicateFamilies() throws {
        let checks = try inspection()
        let attachment = ExchangeGraph.canonicalStrings([Profile.groveClinicalRecordAttachment])
        let input: [String: Any] = [
            "resourceType": "DocumentReference",
            "meta": ["profile": attachment],
            "status": "current",
            "identifier": [
                [
                    "type": ["coding": [["system": "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role", "code": "source-record"]]],
                    "value": "wrong"
                ]
            ],
            "relatesTo": [["code": "Appends", "target": ["reference": "DocumentReference/primary"]]],
            "content": [["attachment": ["contentType": "application/json", "extension": [["url": "https://example.org/empty"]]]]],
            "contained": [["resourceType": "Patient", "meta": ["versionId": "1"]]]
        ]
        let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: input))
        let selected = try #require(try checks.select(written))
        let identity = try #require(selected.direct.first)
        let registration = try #require(GeneratedProfileValidation.clinicalAdmissionRegistrations.first { $0.identity == identity })
        let result = try checks.inspect(written, claims: attachment, link: .notRequired)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "profile.generated-binding" && $0.location == "DocumentReference.relatesTo[0].code" })
        #expect(result.diagnostics.contains { $0.code == "profile.generated-inherited" && $0.location == "DocumentReference.identifier[0].value" })
        #expect(result.diagnostics.contains {
            $0.code == "profile.generated-inherited" && $0.location == "DocumentReference.content[0].attachment.extension[0]"
        })
        #expect(result.diagnostics.contains { $0.code == "clinical-record-payload-1" && $0.location == "DocumentReference.content[0].attachment" })
        let domainRule = try #require(registration.containmentRules.dropFirst().first)
        #expect(result.diagnostics.contains { $0.location == "DocumentReference" && $0.reason.contains("rule \(domainRule) failed") })
        #expect(Set(result.diagnostics).count == result.diagnostics.count)
    }

    @Test
    func invalidSelectionAndStaleCoverageRefuseNativeInspection() throws {
        let checks = try inspection()
        let mode = try #require(GeneratedProfileValidation.clinicalProfileSelections.first)
        let claims = mode.direct.map(\.canonical)
        for invalid in [claims + claims, claims.map { $0 + "|0.10.0" }, claims + ["https://example.org/unknown"]] {
            let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: [
                "resourceType": "DocumentReference", "meta": ["profile": invalid]
            ]))
            #expect(try checks.select(written) == nil)
        }
        #expect(ClinicalAdmission.inspection(
            modes: GeneratedProfileValidation.clinicalProfileSelections,
            applications: GeneratedProfileValidation.clinicalAdmissionApplications,
            registrations: GeneratedProfileValidation.clinicalAdmissionRegistrations,
            coverage: "stale"
        ) == nil)
    }

    @Test
    func clinicalCancellationPropagates() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let checks = try ClinicalAdmissionIntegrationTests().inspection()
            let written = try LosslessJSONValue(parsing: Data(#"{"resourceType":"DocumentReference"}"#.utf8))
            _ = try checks.select(written)
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}
