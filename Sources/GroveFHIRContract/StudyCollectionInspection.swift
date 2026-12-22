//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

package import Foundation


/// Scoped inspection of the collection shape emitted by Study publication and task delivery.
package enum StudyCollectionInspection {
    package enum Purpose: Sendable {
        case definitions
        case delivery
    }

    /// Publication resolution, result receipts and receiver history remain the caller's existing checks.
    /// This route does not infer those facts from entries or run a Questionnaire pair from a claim.
    package static func inspect(json: Data, purpose: Purpose) throws -> ProfileValidationResult {
        try Task.checkCancellation()
        let written = try LosslessJSONValue(parsing: json)
        let pending = WearableProfileValidator.diagnostic(
            "profile.graph-coverage", "Bundle", "Study collection linkage requires purpose-specific validation"
        )
        guard let root = written.object, root["resourceType"]?.string == "Bundle", root["type"]?.string == "collection",
              root["_resourceType"] == nil, root["_type"] == nil, root["_entry"] == nil,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(root), let entries = root["entry"]?.array else {
            try Task.checkCancellation()
            return .init(errors: [], unresolved: [pending])
        }
        var errors: [ProducerDiagnostic] = []
        var unresolved = [pending]
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            let result: ProfileValidationResult
            if let members = entry.object, members["_resource"] == nil, !StructuralRuleEvaluator.hasUnprovedModifierContext(members),
               let resource = members["resource"], let type = resource.object?["resourceType"]?.string {
                result = try inspectEntry(resource, type: type, purpose: purpose)
            } else {
                result = .init(errors: [], unresolved: [
                    WearableProfileValidator.diagnostic("profile.graph-coverage", "Resource", "Original Study entry is unavailable")
                ])
            }
            let findings = WearableProfileValidator.indexed(result, at: index)
            if result.outcome == .invalid {
                errors += findings
            } else if result.outcome == .indeterminate {
                unresolved += findings
            }
        }
        try Task.checkCancellation()
        return .init(errors: errors, unresolved: unresolved)
    }

    private static func inspectEntry(
        _ written: LosslessJSONValue, type: String, purpose: Purpose
    ) throws -> ProfileValidationResult {
        switch (purpose, type) {
        case (.definitions, "PlanDefinition"), (.definitions, "ActivityDefinition"), (.delivery, "Task"):
            return try StudyProfileInspection.inspect(written, expectedType: type).result
        case (.definitions, "Questionnaire"), (.delivery, "QuestionnaireResponse"):
            return try QuestionnaireProfileInspection.inspect(written, expectedType: type).result
        default:
            return .init(errors: [], unresolved: [
                WearableProfileValidator.diagnostic("profile.unsupported-resource", "Resource", "No exact Study collection resource selection")
            ])
        }
    }
}
