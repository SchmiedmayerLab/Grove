//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation


/// Scoped resource inspection; selection does not prove the instrument/response pair or complete the profile.
package struct QuestionnaireResourceInspection: Sendable {
    package let selected: Bool
    package let result: ProfileValidationResult
}

package struct QuestionnaireProfileInspection: Sendable {
    struct Mode: Sendable {
        let resourceType: String
        let direct: ProfileSnapshotIdentity
        let sdcBase: ProfileSnapshotIdentity
        let unresolvedProfileReferenceIDs: [Int]
        let containmentRules: [Int]
    }

    private struct Prepared: Sendable {
        let mode: Mode
        let common: ProfileAdmissionEvaluator.Plan
    }

    private static let generated = prepare(
        modes: GeneratedProfileValidation.questionnaireAdmissionModes,
        applications: GeneratedProfileValidation.questionnaireAdmissionApplications,
        coverage: GeneratedProfileValidation.questionnaireAdmissionCoverageSHA256
    )

    private let plans: [String: Prepared]

    static func prepare(
        modes: [Mode], applications: [ProfileAdmissionEvaluator.Application], coverage: String
    ) -> QuestionnaireProfileInspection? {
        guard modes.count == 2, applications.count == 2,
              Set(modes.map(\.resourceType)) == ["Questionnaire", "QuestionnaireResponse"],
              Set(applications.map(\.identity)).count == applications.count,
              coverage == GeneratedProfileValidation.coverageSHA256 else {
            return nil
        }
        var plans: [String: Prepared] = [:]
        for mode in modes {
            let response = mode.resourceType == "QuestionnaireResponse"
            let claim = ExchangeGraph.canonicalStrings([response ? Profile.groveQuestionnaireResponse : Profile.groveQuestionnaire])
            let sdcCanonical = "http://hl7.org/fhir/uv/sdc/StructureDefinition/" + (response ? "sdc-questionnaireresponse" : "sdc-questionnaire")
            let identity = mode.direct.inventoryKey
            guard claim.count == 1, claim.first?.utf8.elementsEqual(mode.direct.canonical.utf8) == true,
                  mode.sdcBase.package == "hl7.fhir.uv.sdc#4.0.0", mode.sdcBase.version == "4.0.0",
                  mode.sdcBase.canonical.utf8.elementsEqual(sdcCanonical.utf8),
                  GeneratedProfileValidation.structuralProfiles[mode.sdcBase.inventoryKey]?.resourceType == mode.resourceType,
                  Set(mode.unresolvedProfileReferenceIDs).count == mode.unresolvedProfileReferenceIDs.count,
                  mode.unresolvedProfileReferenceIDs.allSatisfy({ $0 >= 0 }),
                  let application = applications.first(where: { $0.identity == identity }),
                  !mode.containmentRules.isEmpty, Set(mode.containmentRules).count == mode.containmentRules.count,
                  Set(mode.containmentRules).isSubset(of: application.unresolved),
                  StaticDomainContainmentEvaluator.ruleIDs(for: identity) == mode.containmentRules,
                  let common = ProfileAdmissionEvaluator.makePlan(
                      applications: [application], resourceType: mode.resourceType, inventoryCoverage: coverage
                  ) else {
                return nil
            }
            plans[mode.resourceType] = .init(mode: mode, common: common)
        }
        return .init(plans: plans)
    }

    package static func inspect(_ written: LosslessJSONValue, expectedType: String) throws -> QuestionnaireResourceInspection {
        try Task.checkCancellation()
        guard let generated, let root = written.object, let prepared = generated.selected(root, expectedType: expectedType) else {
            try Task.checkCancellation()
            return .init(selected: false, result: .init(errors: [], unresolved: [
                WearableProfileValidator.diagnostic("profile.unsupported-claim", expectedType, "No exact Questionnaire snapshot selection")
            ]))
        }
        var remaining = 4096
        var summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(root, plan: prepared.common, skipping: [], remaining: &remaining)
        try StaticDomainContainmentEvaluator.collectFailures(
            root, profileIdentity: prepared.mode.direct.inventoryKey, remaining: &remaining, into: &summary.failures
        )
        try Task.checkCancellation()
        var seen: Set<AdmissionFailure> = []
        summary.failures = summary.failures.filter { seen.insert($0).inserted }
        return .init(selected: true, result: .init(errors: summary.diagnostics(after: []), unresolved: [
            WearableProfileValidator.diagnostic("profile.graph-coverage", expectedType, "Questionnaire profile proof is incomplete")
        ]))
    }

    private func selected(_ root: [String: LosslessJSONValue], expectedType: String) -> Prepared? {
        guard root["resourceType"]?.string?.utf8.elementsEqual(expectedType.utf8) == true,
              root["_resourceType"] == nil, !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
              let meta = root["meta"]?.object, !StructuralRuleEvaluator.hasUnprovedModifierContext(meta),
              let prepared = plans[expectedType] else {
            return nil
        }
        let claims = BundleWrittenEntryChecks.claims(in: root)
        guard claims.count == 1, claims[0].utf8.elementsEqual(prepared.mode.direct.canonical.utf8) else {
            return nil
        }
        return prepared
    }
}
