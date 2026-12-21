//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract


struct StudyAdmissionTests {
    @Test(arguments: ["PlanDefinition", "ResearchStudy", "ResearchSubject"])
    func unprofiledContextUsesBaseStatusRules(_ type: String) throws {
        let missing = LosslessJSONValue.object(["resourceType": .string(type)])
        let absent = try #require(StudyProfileInspection.inspectUnprofiledContext(missing))
        #expect(absent.outcome == .invalid)
        #expect(absent.diagnostics.contains { $0.location == type + ".status" })

        let wrong = LosslessJSONValue.object(["resourceType": .string(type), "status": .string("not-a-status")])
        let invalid = try #require(StudyProfileInspection.inspectUnprofiledContext(wrong))
        #expect(invalid.outcome == .invalid)
        #expect(invalid.diagnostics.contains { $0.location == type + ".status" && $0.code == "profile.generated-binding" })
    }

    @Test(arguments: ["PlanDefinition", "ResearchStudy", "ResearchSubject"])
    func unprofiledContextRejectsVersionedContainedResource(_ type: String) throws {
        let identity = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/" + type, "4.0.1"]
        let rules = StaticDomainContainmentEvaluator.ruleIDs(for: identity)
        try #require(rules.count == 3)
        let patient = LosslessJSONValue.object([
            "resourceType": .string("Patient"), "meta": .object(["versionId": .string("1")])
        ])
        let input = LosslessJSONValue.object([
            "resourceType": .string(type), "status": .string("active"), "contained": .array([patient])
        ])
        let inspected = try #require(StudyProfileInspection.inspectUnprofiledContext(input))
        #expect(inspected.outcome == .invalid)
        #expect(inspected.diagnostics.contains {
            $0.location == type && $0.reason.contains("rule \(rules[1]) failed")
        })
        #expect(inspected.diagnostics.contains { $0.code == "profile.graph-coverage" && $0.location == type })
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func scopedBaseInspectionPreservesFallback() throws {
        let base: [String: LosslessJSONValue] = ["resourceType": .string("PlanDefinition"), "status": .string("active")]
        let incomplete = try #require(StudyProfileInspection.inspectUnprofiledContext(.object(base)))
        #expect(incomplete.outcome == .indeterminate)
        for field in ["meta", "modifierExtension", "implicitRules"] {
            let unsupported = LosslessJSONValue.object(base.merging([field: .null], uniquingKeysWith: { _, value in value }))
            #expect(StudyProfileInspection.inspectUnprofiledContext(unsupported) == nil)
        }
    }

    @Test
    func exactEffectiveSnapshotsPreserveDeferredBindings() throws {
        for mode in GeneratedProfileValidation.studyAdmissionModes {
            let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: [
                "resourceType": mode.resourceType, "meta": ["profile": [mode.direct.canonical]]
            ]))
            let result = try StudyProfileInspection.inspect(written, expectedType: mode.resourceType)
            #expect(result.selectedIdentity == mode.direct)
            #expect(result.selected)
            #expect(result.result.outcome == .invalid)
            // These are the exact required binding IDs from the pinned Study snapshots.
            let expectedBindings: [Int] = switch mode.resourceType {
            case "PlanDefinition": [24885, 24945, 24993, 25031, 25049, 25055, 25061, 25067, 25073]
            case "Task": [25262]
            default: []
            }
            #expect(result.unresolvedCrossVersionBindingRuleIDs == expectedBindings)
            #expect(result.result.diagnostics.contains { $0.code == "profile.study-cross-version-binding" } == !expectedBindings.isEmpty)
            let profile = try #require(GeneratedProfileValidation.structuralProfiles[mode.direct.inventoryKey])
            let field = try #require(profile.fields.map { GeneratedProfileValidation.structuralFields[$0] }.first { $0.name == "status" })
            let required = try #require(field.checks.first { $0.predicate == .minimum(1) })
            #expect(result.result.diagnostics.contains {
                $0.location == mode.resourceType + ".status" && $0.reason.contains("rule \(required.id) failed")
            })
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func wrongProfileAndMixedClaimsStayUnresolved() throws {
        for mode in GeneratedProfileValidation.studyAdmissionModes {
            let claim = mode.direct.canonical
            for claims in [[claim, claim], [claim + "|0.10.0"], [claim, mode.base.canonical], ["https://example.org/wrong"]] {
                let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: [
                    "resourceType": mode.resourceType, "meta": ["profile": claims]
                ]))
                let result = try StudyProfileInspection.inspect(written, expectedType: mode.resourceType)
                #expect(result.selectedIdentity == nil)
                #expect(!result.selected && result.result.outcome == .indeterminate)
            }
        }
        #expect(StudyProfileInspection.prepare(
            modes: GeneratedProfileValidation.studyAdmissionModes,
            applications: GeneratedProfileValidation.studyAdmissionApplications,
            coverage: "stale"
        ) == nil)
    }

    @Test
    func collectionPurposeKeepsEntryIdentityAndSeparateLinkCoverage() throws {
        let plan = try #require(GeneratedProfileValidation.studyAdmissionModes.first { $0.resourceType == "PlanDefinition" })
        let task = try #require(GeneratedProfileValidation.studyAdmissionModes.first { $0.resourceType == "Task" })
        let data = try JSONSerialization.data(withJSONObject: [
            "resourceType": "Bundle", "type": "collection",
            "entry": [
                ["resource": ["resourceType": "PlanDefinition", "meta": ["profile": [plan.direct.canonical]]]],
                ["resource": ["resourceType": "Task", "meta": ["profile": [task.direct.canonical]]]]
            ]
        ])
        let definitions = try StudyCollectionInspection.inspect(json: data, purpose: .definitions)
        #expect(definitions.diagnostics.contains { $0.location == "Bundle.entry[0].resource.status" })
        #expect(definitions.diagnostics.contains { $0.location == "Bundle.entry[1].resource" && $0.code == "profile.unsupported-resource" })
        let delivery = try StudyCollectionInspection.inspect(json: data, purpose: .delivery)
        #expect(delivery.diagnostics.contains { $0.location == "Bundle.entry[1].resource.status" })
        #expect(delivery.diagnostics.contains { $0.location == "Bundle.entry[0].resource" && $0.code == "profile.unsupported-resource" })
        for result in [definitions, delivery] {
            #expect(result.diagnostics.contains { $0.location == "Bundle" && $0.code == "profile.graph-coverage" })
        }
    }

    @Test
    func cancellationPropagatesBeforeCollectionTraversal() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try StudyCollectionInspection.inspect(json: Data(#"{"resourceType":"Bundle","type":"collection","entry":[]}"#.utf8), purpose: .delivery)
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}
