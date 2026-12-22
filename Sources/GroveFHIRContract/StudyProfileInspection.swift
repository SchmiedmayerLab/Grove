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

/// Positive residual root cardinality and Identifier copy findings on one original unprofiled Study context entry.
/// An omitted finding establishes neither absence nor conformance.
struct StudyContextCardinalityEvidence: Sendable {
    struct IdentifierCopy: Sendable {
        let finding: BundleRuleEvidence.Finding
        let identifierIdentity: [String]
        let bindingReference: BundleRuleEvidence.ReferenceObligation.Reference
        /// Locates the nested Identifier. Conformance through this edge remains open.
        let containingDatatypeReference: BundleRuleEvidence.ReferenceObligation.Reference
    }

    let entryIndex: Int
    let identity: [String]
    let inventorySHA256: String
    let findings: [StructuralProfileEvidence.Finding]
    let identifierCopy: IdentifierCopy?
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

    struct ContextIdentifierCopyPlan: Sendable {
        let identifierIdentity: [String]
        let bindingRule: ProfileRuleIdentity
        let bindingReference: BundleRuleEvidence.ReferenceObligation.Reference
        let containingDatatypeReference: BundleRuleEvidence.ReferenceObligation.Reference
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
    private static let unprofiledPlans: [String: ProfileAdmissionEvaluator.Plan] = {
        let contextTypes = Set(["PlanDefinition", "ResearchStudy", "ResearchSubject"])
        var result: [String: ProfileAdmissionEvaluator.Plan] = [:]
        for application in GeneratedProfileValidation.baseStudyContextApplications {
            let identity = application.identity
            guard let profile = GeneratedProfileValidation.structuralProfiles[identity],
                  contextTypes.contains(profile.resourceType),
                  identity == ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/" + profile.resourceType, "4.0.1"],
                  let plan = ProfileAdmissionEvaluator.makePlan(
                      applications: [application],
                      resourceType: profile.resourceType,
                      inventoryCoverage: GeneratedProfileValidation.studyAdmissionCoverageSHA256
                  ), result[profile.resourceType] == nil else {
                return [:]
            }
            result[profile.resourceType] = plan
        }
        return Set(result.keys) == contextTypes ? result : [:]
    }()

    private static let residualPresentBounds: [[String]: Set<Int>] = {
        var result: [[String]: Set<Int>] = [:]
        for application in GeneratedProfileValidation.baseStudyContextApplications {
            let bounds = GeneratedProfileValidation.presentCardinalityProfiles[application.identity]
            let ids = Set((bounds?.direct.values.flatMap { $0 } ?? []) + (bounds?.inherited.values.flatMap { $0 } ?? []))
            result[application.identity] = ids.intersection(application.unresolved)
        }
        return result
    }()

    private let plans: [String: Prepared]

    private static func unprofiledContext(_ written: LosslessJSONValue) -> ProfileAdmissionEvaluator.Plan? {
        guard let root = written.object, root["meta"] == nil, root["_resourceType"] == nil,
              let resourceType = root["resourceType"]?.string, let context = unprofiledPlans[resourceType],
              resourceType.utf8.elementsEqual(context.resourceType.utf8),
              StructuralRuleEvaluator.modifierContextIsKnown(written) else {
            return nil
        }
        return context
    }

    /// A checked entry can also supply the binding witness for its original context-snapshot copy.
    static func contextCardinalityEvidence(
        _ written: LosslessJSONValue, at index: Int, checkedEntry: LosslessJSONValue? = nil
    ) -> StudyContextCardinalityEvidence? {
        guard !Task.isCancelled, written.object?["_meta"] == nil, let context = unprofiledContext(written),
              let identity = context.identities.first, let residual = residualPresentBounds[identity], !residual.isEmpty,
              GeneratedProfileValidation.presentCardinalityCoverageSHA256 == GeneratedProfileValidation.studyAdmissionCoverageSHA256,
              let structure = StructuralRuleEvaluator.evaluate(written, profileIdentity: identity),
              !Task.isCancelled else {
            return nil
        }
        let findings = structure.findings.filter {
            $0.passed && $0.occurrenceCount > 0 && $0.parentIndices.isEmpty && residual.contains($0.rule.id)
        }
        guard !findings.isEmpty else {
            return nil
        }
        return .init(
            entryIndex: index,
            identity: identity,
            inventorySHA256: structure.inventorySHA256,
            findings: findings,
            identifierCopy: contextIdentifierCopy(written, at: index, entry: checkedEntry, structure: structure)
        )
    }

    /// Applies generated base rules to the written, unprofiled StudyContext snapshot.
    /// Reference resolution and remaining obligations still belong to the graph and official validator.
    static func inspectUnprofiledContext(_ written: LosslessJSONValue) -> ProfileValidationResult? {
        guard let root = written.object, let plan = unprofiledContext(written) else {
            return nil
        }
        let resourceType = plan.resourceType
        var remaining = StructuralRuleEvaluator.occurrenceBudget
        var summary = ProfileAdmissionEvaluator.evaluateCheckedRoot(root, plan: plan, skipping: [], remaining: &remaining)
        if root["contained"] != nil || root["_contained"] != nil, let identity = plan.identities.first {
            StaticDomainContainmentEvaluator.appendFailures(
                root, profileIdentity: identity, remaining: &remaining, into: &summary.failures
            )
        }
        return .init(errors: summary.diagnostics(after: []), unresolved: [
            WearableProfileValidator.diagnostic("profile.graph-coverage", resourceType, "Study context resource proof is incomplete")
        ])
    }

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
        let identity = mode.direct.inventoryKey
        guard let bindingIndex = GeneratedProfileValidation.requiredBindingProfiles[identity] else {
            return false
        }
        let deferred = mode.unresolvedCrossVersionBindingRuleIDs
        let unprovedBindings = GeneratedProfileValidation.requiredBindingProfileShapes[bindingIndex].unmapped
        let extra = mode.containmentRules + deferred
        return deferred == deferred.sorted() && Set(deferred).isSubset(of: unprovedBindings) && Set(extra).count == extra.count
            && Set(extra).isSubset(of: application.unresolved)
            && !mode.containmentRules.isEmpty && StaticDomainContainmentEvaluator.ruleIDs(for: identity) == mode.containmentRules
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

extension StudyProfileInspection {
    private static func contextIdentifierCopy(
        _ written: LosslessJSONValue, at index: Int, entry: LosslessJSONValue?, structure: StructuralProfileEvidence
    ) -> StudyContextCardinalityEvidence.IdentifierCopy? {
        guard structure.inventorySHA256 == GeneratedProfileValidation.studyAdmissionCoverageSHA256,
              let plan = GeneratedProfileValidation.studyContextIdentifierCopies[structure.identity],
              let entry, let members = entry.object, members.count == 3, members["fullUrl"]?.string != nil,
              members["resource"] == written, StructuralRuleEvaluator.modifierContextIsKnown(entry),
              let extensions = members["extension"]?.array, extensions.count == 1,
              let key = extensions.first?.object, key.count == 2,
              key["url"]?.hasExactString(BundleWrittenEntryChecks.entryKeyURL) == true,
              let resource = written.object, resource["_identifier"] == nil,
              let identifiers = resource["identifier"]?.array,
              identifiers.allSatisfy({ $0.object != nil && $0.object?["_type"] == nil }) else {
            return nil
        }
        // Only the snapshot copy contributes type evidence. Ordinary sibling Identifiers retain their existing obligations.
        let typed = identifiers.indices.filter { identifiers[$0].object?["type"] != nil }
        guard typed.count == 1, let offset = typed.first,
              BundleWrittenEntryChecks.hasExactIdentifierCopy(
                  identifiers[offset],
                  of: key["valueIdentifier"],
                  codingSystem: Canonicals.identifierRoleCodeSystemValue,
                  code: GroveIdentifierRole.contextSnapshot.rawValue
              ), !Task.isCancelled else {
            return nil
        }
        return .init(
            finding: .init(rule: plan.bindingRule, status: .verified, entryIndices: [index], resourceLocation: "identifier[\(offset)].type"),
            identifierIdentity: plan.identifierIdentity,
            bindingReference: plan.bindingReference,
            containingDatatypeReference: plan.containingDatatypeReference
        )
    }
}
