//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract


struct QuestionnaireAdmissionTests {
    @Test
    func exactGroveSelectionsAndResourceFailuresRemainScoped() throws {
        for mode in GeneratedProfileValidation.questionnaireAdmissionModes {
            let input: [String: Any] = ["resourceType": mode.resourceType, "meta": ["profile": [mode.direct.canonical]]]
            let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: input))
            let result = try QuestionnaireProfileInspection.inspect(written, expectedType: mode.resourceType)
            #expect(result.selected)
            #expect(result.result.outcome == .invalid)
            let status = try #require(GeneratedProfileValidation.structuralProfiles[mode.direct.inventoryKey])
                .fields.map { GeneratedProfileValidation.structuralFields[$0] }.first { $0.name == "status" }
            let field = try #require(status)
            let minimum = try #require(field.checks.first { $0.predicate == .minimum(1) })
            #expect(result.result.diagnostics.contains {
                $0.location == mode.resourceType + ".status" && $0.reason.contains("rule \(minimum.id) failed")
            })
            #expect(!WearableProfileValidator.admissionQualified)
        }
    }

    @Test
    func rejectsMixedVersionedOrSDCOnlyClaims() throws {
        for mode in GeneratedProfileValidation.questionnaireAdmissionModes {
            let claim = mode.direct.canonical
            for claims in [[claim, claim], [claim + "|0.10.0"], [mode.sdcBase.canonical], [claim, mode.sdcBase.canonical]] {
                let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: [
                    "resourceType": mode.resourceType, "meta": ["profile": claims]
                ]))
                let result = try QuestionnaireProfileInspection.inspect(written, expectedType: mode.resourceType)
                #expect(!result.selected)
                #expect(result.result.outcome == .indeterminate)
            }
        }
        #expect(QuestionnaireProfileInspection.prepare(
            modes: GeneratedProfileValidation.questionnaireAdmissionModes,
            applications: GeneratedProfileValidation.questionnaireAdmissionApplications,
            coverage: "stale"
        ) == nil)
    }

    @Test
    func cancellationPropagates() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let written = try LosslessJSONValue(parsing: Data(#"{"resourceType":"QuestionnaireResponse"}"#.utf8))
            _ = try QuestionnaireProfileInspection.inspect(written, expectedType: "QuestionnaireResponse")
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}
