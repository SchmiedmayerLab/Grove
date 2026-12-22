//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

/// Scoped written profile inspection. Recording format, artifact custody and graph identity
/// remain governed by the existing checked ExchangeGraph and record policy.
package enum RecordingDocumentInspection {
    private struct Prepared: Sendable {
        let selector: DocumentProfileSelector
        let plans: [DocumentProfileSelection: ProfileAdmissionEvaluator.Plan]
    }

    private static let prepared = prepare()

    private static func prepare() -> Prepared? {
        let modes = GeneratedProfileValidation.recordingProfileSelections
        let applications = GeneratedProfileValidation.recordingAdmissionApplications
        let coverage = GeneratedProfileValidation.recordingAdmissionCoverageSHA256
        guard let selector = DocumentProfileSelector(modes: modes, family: .recording),
              coverage == GeneratedProfileValidation.coverageSHA256,
              Set(applications.map(\.identity)).count == applications.count,
              modes.allSatisfy({ $0.imposed.isEmpty }),
              Set(applications.map(\.identity)) == Set(modes.flatMap(\.evaluationProfiles).map(\.inventoryKey)) else {
            return nil
        }
        let byIdentity = Dictionary(uniqueKeysWithValues: applications.map { ($0.identity, $0) })
        var plans: [DocumentProfileSelection: ProfileAdmissionEvaluator.Plan] = [:]
        for mode in modes {
            let rows = mode.evaluationProfiles.compactMap { byIdentity[$0.inventoryKey] }
            guard rows.count == mode.evaluationProfiles.count, let plan = ProfileAdmissionEvaluator.makePlan(
                applications: rows, resourceType: "DocumentReference", inventoryCoverage: coverage
            ) else {
                return nil
            }
            plans[mode] = plan
        }
        return Prepared(selector: selector, plans: plans)
    }

    package static func inspect(_ written: LosslessJSONValue) throws -> ProfileValidationResult {
        try Task.checkCancellation()
        guard let prepared, let selection = try prepared.selector.select(written),
              let plan = prepared.plans[selection], let root = written.object else {
            return .init(errors: [], unresolved: [
                WearableProfileValidator.diagnostic("profile.unsupported-claim", "DocumentReference", "No exact recording selection")
            ])
        }
        var remaining = 4096
        let summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(root, plan: plan, skipping: [], remaining: &remaining)
        try Task.checkCancellation()
        return .init(errors: summary.diagnostics(after: []), unresolved: [
            WearableProfileValidator.diagnostic(
                "profile.graph-coverage", "DocumentReference", "Recording profile, identity and attachment custody coverage is incomplete"
            )
        ])
    }
}
