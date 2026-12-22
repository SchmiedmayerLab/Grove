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

    @Test
    func annotationsAndActorPolicyDoNotSupplyRuntimeProof() throws {
        let application = try #require(GeneratedProfileValidation.clinicalAdmissionApplications.first { $0.identity == Self.document })
        let disposition = try #require(GeneratedProfileValidation.snapshotRuleDispositions[Self.document])
        #expect(!application.annotations.isEmpty)
        #expect(!application.actorPolicy.isEmpty)
        #expect(application.annotations == disposition.annotations)
        #expect(application.actorPolicy == disposition.actorPolicy)
        #expect(Set(application.annotations + application.actorPolicy).isDisjoint(with: application.unresolved))
        #expect(ProfileAdmissionEvaluator.makePlan(
            applications: [application], resourceType: "DocumentReference", inventoryCoverage: GeneratedProfileValidation.coverageSHA256
        ) != nil)
        let unresolved = try #require(application.unresolved.first)
        let annotation = try #require(application.annotations.first)
        let actor = try #require(application.actorPolicy.first)
        let swapped = replacing(
            application,
            annotations: Array(application.annotations.dropFirst()) + [unresolved],
            actorPolicy: application.actorPolicy,
            unresolved: Array(application.unresolved.dropFirst()) + [annotation]
        )
        let reclassified = replacing(
            application,
            annotations: application.annotations,
            actorPolicy: Array(application.actorPolicy.dropFirst()),
            unresolved: application.unresolved + [actor]
        )
        for changed in [swapped, reclassified] {
            #expect(ProfileAdmissionEvaluator.makePlan(
                applications: [changed], resourceType: "DocumentReference", inventoryCoverage: GeneratedProfileValidation.coverageSHA256
            ) == nil)
        }
        #expect(!AdmissionSummary().complete)
        #expect(!WearableProfileValidator.admissionQualified)
    }

    private func replacing(
        _ application: ProfileAdmissionEvaluator.Application, annotations: [Int], actorPolicy: [Int], unresolved: [Int]
    ) -> ProfileAdmissionEvaluator.Application {
        .init(
            identity: application.identity,
            effectiveCount: application.effectiveCount,
            typed: application.typed,
            structural: application.structural,
            nested: application.nested,
            inherited: application.inherited,
            binding: application.binding,
            opaque: application.opaque,
            presence: application.presence,
            staticInvariant: application.staticInvariant,
            annotations: annotations,
            actorPolicy: actorPolicy,
            unresolved: unresolved,
            typedFallback: application.typedFallback,
            sourceTypes: application.sourceTypes,
            choiceApplicability: application.choiceApplicability,
            identifierSliceBindings: application.identifierSliceBindings,
            opaqueFields: application.opaqueFields,
            typedPresenceOverlap: application.typedPresenceOverlap
        )
    }
}
