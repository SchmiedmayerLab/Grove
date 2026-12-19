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
            #expect(result.unresolvedCrossVersionBindingRuleIDs == mode.unresolvedCrossVersionBindingRuleIDs)
            let expectedCount = mode.resourceType == "PlanDefinition" ? 8 : mode.resourceType == "Task" ? 1 : 0
            #expect(result.unresolvedCrossVersionBindingRuleIDs.count == expectedCount)
            #expect(result.result.diagnostics.contains { $0.code == "profile.study-cross-version-binding" } == (expectedCount > 0))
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
