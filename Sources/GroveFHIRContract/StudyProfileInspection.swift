//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

/// One scoped Study resource result. The publication, enrollment, and delivery obligations remain separate.
package struct StudyResourceInspection: Sendable {
    /// The actual selected snapshot, retained for internal scope attribution.
    let selectedIdentity: ProfileSnapshotIdentity?
    package var selected: Bool { selectedIdentity != nil }
    package let result: ProfileValidationResult
    package let unresolvedCrossVersionBindingRuleIDs: [Int]
}

package struct StudyProfileInspection: Sendable {
    struct Mode: Sendable {
        let resourceType: String
        let direct: ProfileSnapshotIdentity
        let base: ProfileSnapshotIdentity
        let unresolvedProfileReferenceIDs: [Int]
        let unresolvedCrossVersionBindingRuleIDs: [Int]
        let containmentRules: [Int]
    }

    private struct Prepared: Sendable {
        let mode: Mode
        let common: ProfileAdmissionEvaluator.Plan
        let deferredBindingDiagnostic: ProducerDiagnostic?
    }

    private static let generated = prepare(
        modes: GeneratedProfileValidation.studyAdmissionModes,
        applications: GeneratedProfileValidation.studyAdmissionApplications,
        coverage: GeneratedProfileValidation.studyAdmissionCoverageSHA256
    )

    private let plans: [String: Prepared]

    // The canonical identities come from the shared exchange contract.
    private static func expectedModes() -> [String: String] {
        let types: [(String, [String])] = [
            ("PlanDefinition", ExchangeGraph.canonicalStrings([Profile.groveStudyProtocol])),
            ("ActivityDefinition", ExchangeGraph.canonicalStrings([Profile.groveStudyComponent, Profile.groveStudyQuestionnaireComponent])),
            ("Task", ExchangeGraph.canonicalStrings([Profile.groveStudyTask, Profile.groveStudyQuestionnaireTask]))
        ]
        let rows = types.flatMap { type, claims in claims.map { ($0, type) } }
        guard Set(rows.map { $0.0 }).count == rows.count else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: rows)
    }

    static func prepare(
        modes: [Mode], applications: [ProfileAdmissionEvaluator.Application], coverage: String
    ) -> StudyProfileInspection? {
        let expected = expectedModes()
        guard modes.count == 5, applications.count == 5, expected.count == 5,
              Set(modes.map(\.direct.canonical)) == Set(expected.keys),
              Set(applications.map(\.identity)).count == applications.count,
              coverage == GeneratedProfileValidation.coverageSHA256 else {
            return nil
        }
        var plans: [String: Prepared] = [:]
        for mode in modes {
            let identity = mode.direct.inventoryKey
            guard expected[mode.direct.canonical] == mode.resourceType,
                  validBase(mode, modes: modes),
                  Set(mode.unresolvedProfileReferenceIDs).count == mode.unresolvedProfileReferenceIDs.count,
                  mode.unresolvedProfileReferenceIDs.allSatisfy({ $0 >= 0 }),
                  let application = applications.first(where: { $0.identity == identity }),
                  let common = ProfileAdmissionEvaluator.makePlan(
                      applications: [application], resourceType: mode.resourceType, inventoryCoverage: coverage
                  ),
                  validAdditionalOwnership(mode, application: application) else {
                return nil
            }
            let ids = mode.unresolvedCrossVersionBindingRuleIDs.map(String.init).joined(separator: ", ")
            let diagnostic = ids.isEmpty ? nil : WearableProfileValidator.diagnostic(
                "profile.study-cross-version-binding", mode.resourceType, "Required cross-version binding rules remain unresolved: " + ids
            )
            plans[mode.direct.canonical] = .init(mode: mode, common: common, deferredBindingDiagnostic: diagnostic)
        }
        return .init(plans: plans)
    }

    private static func validBase(_ mode: Mode, modes: [Mode]) -> Bool {
        guard mode.base.inventoryKey.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 < 128 } }),
              GeneratedProfileValidation.structuralProfiles[mode.base.inventoryKey]?.resourceType == mode.resourceType else {
            return false
        }
        let questionnaireComponent = ExchangeGraph.canonicalStrings([Profile.groveStudyQuestionnaireComponent])
        let questionnaireTask = ExchangeGraph.canonicalStrings([Profile.groveStudyQuestionnaireTask])
        let specialized = questionnaireComponent.contains(mode.direct.canonical) || questionnaireTask.contains(mode.direct.canonical)
        if specialized {
            let profiles = mode.resourceType == "Task" ? [Profile.groveStudyTask] : [Profile.groveStudyComponent]
            let canonical = ExchangeGraph.canonicalStrings(profiles)
            return modes.contains { canonical.contains($0.direct.canonical) && $0.direct == mode.base }
        }
        return mode.base.package == "hl7.fhir.r4.core#4.0.1" && mode.base.version == "4.0.1"
            && mode.base.canonical.utf8.elementsEqual(("http://hl7.org/fhir/StructureDefinition/" + mode.resourceType).utf8)
    }

    private static func validAdditionalOwnership(_ mode: Mode, application: ProfileAdmissionEvaluator.Application) -> Bool {
        let deferred = mode.unresolvedCrossVersionBindingRuleIDs
        let expectedCount = mode.resourceType == "PlanDefinition" ? 8 : mode.resourceType == "Task" ? 1 : 0
        let extra = mode.containmentRules + deferred
        return deferred.count == expectedCount && !mode.containmentRules.isEmpty && Set(extra).count == extra.count
            && Set(extra).isSubset(of: application.unresolved)
            && StaticDomainContainmentEvaluator.ruleIDs(for: mode.direct.inventoryKey) == mode.containmentRules
    }

    package static func inspect(_ written: LosslessJSONValue, expectedType: String) throws -> StudyResourceInspection {
        try Task.checkCancellation()
        guard let generated, let root = written.object, let prepared = generated.selected(root, expectedType: expectedType) else {
            try Task.checkCancellation()
            return .init(
                selectedIdentity: nil,
                result: .init(errors: [], unresolved: [
                    WearableProfileValidator.diagnostic("profile.unsupported-claim", expectedType, "No exact Study snapshot selection")
                ]),
                unresolvedCrossVersionBindingRuleIDs: []
            )
        }
        var remaining = 4096
        var summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(root, plan: prepared.common, skipping: [], remaining: &remaining)
        try StaticDomainContainmentEvaluator.collectFailures(
            root,
            profileIdentity: prepared.mode.direct.inventoryKey,
            remaining: &remaining,
            into: &summary.failures
        )
        try Task.checkCancellation()
        var seen: Set<AdmissionFailure> = []
        summary.failures = summary.failures.filter { seen.insert($0).inserted }
        var unresolved = [WearableProfileValidator.diagnostic("profile.graph-coverage", expectedType, "Study resource proof is incomplete")]
        if let diagnostic = prepared.deferredBindingDiagnostic {
            unresolved.append(diagnostic)
        }
        return .init(
            selectedIdentity: prepared.mode.direct,
            result: .init(errors: summary.diagnostics(after: []), unresolved: unresolved),
            unresolvedCrossVersionBindingRuleIDs: prepared.mode.unresolvedCrossVersionBindingRuleIDs
        )
    }

    private func selected(_ root: [String: LosslessJSONValue], expectedType: String) -> Prepared? {
        guard root["resourceType"]?.string?.utf8.elementsEqual(expectedType.utf8) == true,
              root["_resourceType"] == nil, !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
              let meta = root["meta"]?.object, !StructuralRuleEvaluator.hasUnprovedModifierContext(meta) else {
            return nil
        }
        let claims = BundleWrittenEntryChecks.claims(in: root)
        guard claims.count == 1, let prepared = plans[claims[0]], prepared.mode.resourceType == expectedType,
              claims[0].utf8.elementsEqual(prepared.mode.direct.canonical.utf8) else {
            return nil
        }
        return prepared
    }
}
