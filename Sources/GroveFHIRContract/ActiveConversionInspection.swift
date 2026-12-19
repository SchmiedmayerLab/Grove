//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

/// Scoped inspection of active conversion Provenance. A compatible resource type alone leaves the target profile pending.
package enum ActiveConversionInspection {
    struct Targets: Sendable {
        let rule: Int
        let profiles: [String: Set<String>]
    }

    private struct Selection: Sendable {
        let plan: ProfileAdmissionEvaluator.Plan
        let targets: Targets
    }

    private static let selections = prepare()

    private static func prepare() -> [String: Selection] {
        let apps = GeneratedProfileValidation.activeConversionApplications
        let targets = GeneratedProfileValidation.activeConversionTargets
        guard apps.count == 6, targets.count == apps.count,
              let plans = ProfileAdmissionEvaluator.makePlans(
                  applications: apps, resourceType: "Provenance", inventoryCoverage: GeneratedProfileValidation.activeConversionCoverage
              ) else {
            return [:]
        }
        var result: [String: Selection] = [:]
        for app in apps {
            guard let plan = plans[app.identity], let policy = targets[app.identity], !policy.profiles.isEmpty,
                  app.unresolved.contains(policy.rule), result[app.identity[1]] == nil else {
                return [:]
            }
            result[app.identity[1]] = .init(plan: plan, targets: policy)
        }
        return result
    }

    package static func inspect(_ written: LosslessJSONValue) throws -> ProfileValidationResult {
        try inspect(written, resolvedTarget: { _, _ in nil })
    }

    static func inspect(
        _ written: LosslessJSONValue, resolvedTarget: (Int, String) -> (type: String, claims: [String])?
    ) throws -> ProfileValidationResult {
        try Task.checkCancellation()
        let diagnostic = WearableProfileValidator.diagnostic
        guard let root = written.object, root["resourceType"]?.string == "Provenance", root["_resourceType"] == nil,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(root), let meta = root["meta"]?.object,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(meta) else {
            return .init(errors: [], unresolved: [diagnostic("profile.unsupported-claim", "Provenance", "Unsupported active Provenance input")])
        }
        let claims = BundleWrittenEntryChecks.claims(in: root)
        guard claims.count == 1, claims[0].utf8.allSatisfy({ $0 < 128 }), let selected = selections[claims[0]] else {
            return .init(errors: [], unresolved: [diagnostic("profile.unsupported-claim", "Provenance", "No exact active conversion selection")])
        }
        var remaining = 4096
        let summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(root, plan: selected.plan, skipping: [], remaining: &remaining)
        var errors = summary.diagnostics(after: [])
        var pending = [diagnostic("profile.graph-coverage", "Provenance", "Active conversion profile proof is incomplete")]
        if let targets = root["target"]?.array, root["_target"] == nil, targets.count <= remaining {
            for (index, target) in targets.enumerated() {
                try Task.checkCancellation()
                let location = "Provenance.target[\(index)]"
                guard let reference = target.object, reference.count <= 2,
                      reference.keys.allSatisfy({ $0 == "reference" || $0 == "type" }), let literal = reference["reference"]?.string,
                      let actual = resolvedTarget(index, literal),
                      reference["type"].map({ $0.string == actual.type }) ?? true else {
                    pending.append(diagnostic("profile.reference-target", location, "Original target identity is unresolved"))
                    continue
                }
                guard let profiles = selected.targets.profiles[actual.type] else {
                    errors.append(diagnostic("profile.conversion-target-type", location, "The exact target rule \(selected.targets.rule) failed"))
                    continue
                }
                let recognized = profiles.contains("http://hl7.org/fhir/StructureDefinition/" + actual.type)
                    || actual.claims.contains { $0.utf8.allSatisfy { $0 < 128 } && profiles.contains($0) }
                let reason = recognized ? "Target profile conformance remains unresolved" : "Direct target profile coverage is unresolved"
                pending.append(diagnostic("profile.conversion-target-pending", location, reason))
            }
        }
        try Task.checkCancellation()
        return .init(errors: errors, unresolved: pending)
    }
}
