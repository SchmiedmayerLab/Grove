//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct ProfileAdmissionEvaluatorTests {
    private static let document = [
        "org.grovealliance.fhir.clinical-records#0.10.0",
        "https://grovealliance.org/fhir/clinical-records/StructureDefinition/grove-clinical-record-document",
        "0.10.0"
    ]

    @Test
    func clinicalPredicatesKeepOriginalResourceLocations() throws {
        let written = try LosslessJSONValue(parsing: Data(#"{"resourceType":"DocumentReference","status":"Current"}"#.utf8))
        let root = try #require(written.object)
        let identity = Self.document
        let direct = try #require(GeneratedProfileValidation.structuralProfiles[identity])
        let nested = try #require(GeneratedProfileValidation.nestedStructuralProfiles[identity])
        let binding = try #require(GeneratedProfileValidation.requiredBindingProfiles[identity])
        var remaining = 4096
        var failures: [AdmissionFailure] = []
        StructuralRuleEvaluator.collectFailures(
            root,
            fields: (direct.fields, StructuralRuleEvaluator.nestedSelection([nested])),
            skipping: [],
            remaining: &remaining,
            into: &failures
        )
        RequiredBindingEvaluator.collectFailures(
            root,
            fields: GeneratedProfileValidation.requiredBindingProfileShapes[binding].fields,
            skipping: [],
            remaining: &remaining,
            into: &failures
        )
        #expect(failures.contains { $0.kind == .structural && $0.location == "DocumentReference.content" })
        #expect(failures.contains { $0.kind == .binding && $0.location == "DocumentReference.status" })
        #expect(failures.allSatisfy { $0.location.hasPrefix("DocumentReference.") })
    }

    @Test
    func missingOrForeignPlanRemainsUnresolved() throws {
        let written = try LosslessJSONValue(parsing: Data(#"{"resourceType":"DocumentReference","status":"Current"}"#.utf8))
        let plan = try #require(HeartRateAdmission.makePlan(adapter: .mobile))
        #expect(try ProfileAdmissionEvaluator.failures(written: written, identity: Self.document, plans: [:]).isEmpty)
        #expect(try ProfileAdmissionEvaluator.failures(written: written, identity: Self.document, plans: [Self.document: plan]).isEmpty)
        #expect(!AdmissionSummary().complete)
        #expect(!WearableProfileValidator.admissionQualified)
    }
}
