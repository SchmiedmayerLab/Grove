//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

/// Scoped checks on the original adapter-only output. Received graph identity and connectivity stay with ExchangeGraph.
package enum AdapterResourceInspection {
    private static let plans = prepare()

    private static func prepare() -> [String: ProfileAdmissionEvaluator.Plan] {
        let catalog = ProfileClaims.adapterOnlyOutputProfiles
        let applications = GeneratedProfileValidation.adapterResourceApplications
        let coverage = GeneratedProfileValidation.adapterResourceCoverage
        guard catalog.count == 4, applications.count == catalog.count else {
            return [:]
        }
        var result: [String: ProfileAdmissionEvaluator.Plan] = [:]
        for (kind, canonical) in catalog {
            let claims = ExchangeGraph.canonicalStrings([canonical])
            let matches = applications.filter { $0.identity.count == 3 && claims == [$0.identity[1]] }
            guard matches.count == 1, let application = matches.first,
                  let rules = GeneratedProfileValidation.adapterInvariants[application.identity], !rules.isEmpty,
                  Set(rules.map(\.id)).count == rules.count, Set(rules.map(\.id)).isSubset(of: application.unresolved),
                  let plan = ProfileAdmissionEvaluator.makePlan(
                applications: matches, resourceType: kind, inventoryCoverage: coverage
            ) else {
                return [:]
            }
            result[kind] = plan
        }
        return result
    }

    package static func inspect(_ written: LosslessJSONValue) throws -> ProfileValidationResult {
        try Task.checkCancellation()
        guard let root = written.object, let kind = root["resourceType"]?.string, root["_resourceType"] == nil,
              let plan = plans[kind], kind.utf8.elementsEqual(plan.resourceType.utf8),
              !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
              let meta = root["meta"]?.object, !StructuralRuleEvaluator.hasUnprovedModifierContext(meta),
              BundleWrittenEntryChecks.matchesMode(BundleWrittenEntryChecks.claims(in: root), type: kind) else {
            return .init(errors: [], unresolved: [
                WearableProfileValidator.diagnostic("profile.unsupported-claim", "Resource", "No exact adapter-only snapshot selection")
            ])
        }
        var remaining = 4096
        let summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(root, plan: plan, skipping: [], remaining: &remaining)
        var errors = summary.diagnostics(after: [])
        if let identity = plan.identities.first, let invariants = GeneratedProfileValidation.adapterInvariants[identity] {
            for rule in invariants {
                try Task.checkCancellation()
                if rule.evaluate(root, remaining: &remaining) == .failed {
                    errors.append(WearableProfileValidator.diagnostic(rule.key, rule.location, "The exact pinned profile rule \(rule.id) failed"))
                }
            }
        }
        try Task.checkCancellation()
        return .init(errors: errors, unresolved: [
            WearableProfileValidator.diagnostic("profile.graph-coverage", kind, "Adapter resource profile proof is incomplete")
        ])
    }
}
