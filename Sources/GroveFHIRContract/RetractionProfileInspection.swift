//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

/// The shared evaluator produces definite written-rule failures, not an assertion that every mapped rule executed.
enum RetractionProfileInspection {
    struct Checked {
        let errors: [ProducerDiagnostic]
        let unresolved: [ProducerDiagnostic]
        let catalog: BundleRuleAttributionCatalog.Profile?
        let failedRuleIDs: Set<Int>

        var result: ProfileValidationResult {
            .init(errors: errors, unresolved: unresolved)
        }

        func evidence(verified: [(String, [Int])], entryIndices: [Int]) -> BundleRuleEvidence.Profile? {
            guard let catalog else {
                return nil
            }
            var findings: [BundleRuleEvidence.Finding] = []
            for id in failedRuleIDs.sorted() {
                if let fingerprint = catalog.fingerprints[id] {
                    findings.append(.init(rule: .init(id: id, fingerprint: fingerprint), status: .failed, entryIndices: entryIndices))
                }
            }
            for (key, indices) in verified {
                if let id = GeneratedProfileValidation.retractionGraphRuleIDs[key],
                   !failedRuleIDs.contains(id), let fingerprint = catalog.fingerprints[id] {
                    findings.append(.init(rule: .init(id: id, fingerprint: fingerprint), status: .verified, entryIndices: indices))
                }
            }
            return .init(
                identity: catalog.identity,
                effectiveRuleCount: catalog.effectiveRuleCount,
                effectiveReferenceCount: catalog.effectiveReferenceCount,
                findings: findings
            )
        }
    }

    private static let plans = prepare()

    private static func prepare() -> [String: ProfileAdmissionEvaluator.Plan] {
        let profiles = BundleRuleAttributionCatalog.retractionProfiles
        let applications = GeneratedProfileValidation.retractionAdmissionApplications
        let coverage = GeneratedProfileValidation.retractionAdmissionCoverageSHA256
        guard profiles.count == 2, applications.count == 2,
              Set(profiles.map(\.identity)).count == 2,
              Set(profiles.map(\.identity)) == Set(applications.map(\.identity)) else {
            return [:]
        }
        var result: [String: ProfileAdmissionEvaluator.Plan] = [:]
        for (kind, canonical) in [("Bundle", Profile.groveMobileRetractionBundle), ("Provenance", Profile.groveMobileRetractionProvenance)] {
            let claims = ExchangeGraph.canonicalStrings([canonical])
            let selected = applications.filter { $0.identity.count == 3 && claims == [$0.identity[1]] }
            guard selected.count == 1, let plan = ProfileAdmissionEvaluator.makePlan(
                applications: selected, resourceType: kind, inventoryCoverage: coverage
            ) else {
                return [:]
            }
            result[kind] = plan
        }
        return result
    }

    static func inspect(_ written: LosslessJSONValue, type: String) throws -> Checked {
        try Task.checkCancellation()
        let claims = written.object.map { BundleWrittenEntryChecks.claims(in: $0) } ?? []
        guard let root = written.object, root["resourceType"]?.string?.utf8.elementsEqual(type.utf8) == true,
              root["_resourceType"] == nil, StructuralRuleEvaluator.modifierContextIsKnown(written),
              let plan = plans[type], let identity = plan.identities.first, identity.count == 3,
              claims.count == 1, claims[0].utf8.elementsEqual(identity[1].utf8),
              let catalog = BundleRuleAttributionCatalog.retractionProfiles.first(where: { $0.identity == identity }) else {
            let pending = WearableProfileValidator.diagnostic("profile.unsupported-claim", type, "No exact retained retraction selection")
            return .init(errors: [], unresolved: [pending], catalog: nil, failedRuleIDs: [])
        }
        var remaining = 4096
        let summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(root, plan: plan, skipping: [], remaining: &remaining)
        try Task.checkCancellation()
        let pending = WearableProfileValidator.diagnostic(
            "profile.graph-coverage", type, "Retraction profile and target obligations remain incomplete"
        )
        return .init(
            errors: summary.diagnostics(after: []),
            unresolved: [pending],
            catalog: catalog,
            failedRuleIDs: Set(summary.failures.map(\.ruleID))
        )
    }

    /// A missing required field can prevent model decoding before the written snapshot runs.
    /// Retain only definite profile failures, with graph and reference proof still unresolved.
    static func modelFailures(_ written: LosslessJSONValue, entries: [LosslessJSONValue]) -> [ProducerDiagnostic] {
        guard let envelope = try? inspect(written, type: "Bundle"), envelope.catalog != nil else {
            return []
        }
        var errors = envelope.errors
        for (index, entry) in entries.enumerated() {
            guard let resource = entry.object?["resource"], let inspected = try? inspect(resource, type: "Provenance"),
                  !inspected.errors.isEmpty else {
                continue
            }
            errors += WearableProfileValidator.indexed(.init(errors: inspected.errors, unresolved: []), at: index)
        }
        return Task.isCancelled ? [] : errors
    }
}

extension BundleRuleAttributionCatalog {
    /// Retraction has its own graph obligations. The six active profiles retain their existing catalog.
    static var retractionProfiles: [Profile] {
        guard inventorySHA256 == GeneratedProfileValidation.retractionAdmissionCoverageSHA256 else {
            return []
        }
        return GeneratedProfileValidation.retractionAttributionProfiles
    }
}
