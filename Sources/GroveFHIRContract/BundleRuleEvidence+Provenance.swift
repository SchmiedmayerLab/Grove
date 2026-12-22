//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4


extension BundleRuleEvidence {
    struct ConversionTimeReferences: Sendable {
        let recorded: ReferenceObligation.Reference
        let occurredDateTime: ReferenceObligation.Reference
        let occurredPeriod: ReferenceObligation.Reference
        var types: (occurred: StructuralProfileEvidence.Finding, recorded: StructuralProfileEvidence.Finding)?

        func classify(
            _ root: [String: LosslessJSONValue]
        ) -> (verified: [ReferenceObligation.Reference], inapplicable: [ReferenceObligation.Reference]) {
            var verified: [ReferenceObligation.Reference] = []
            if root["_recorded"] == nil, case .exact = WrittenFHIRInstant.parse(root["recorded"]?.string) {
                verified.append(recorded)
            }
            guard root.keys.allSatisfy({ $0 == "occurredDateTime" || (!$0.hasPrefix("occurred") && !$0.hasPrefix("_occurred")) }),
                  case .exact = WrittenFHIRInstant.parse(root["occurredDateTime"]?.string) else {
                return (verified, [])
            }
            verified.append(occurredDateTime)
            return (verified, [occurredPeriod])
        }

        func containsOnlyEligibleReferences(
            _ profile: Profile,
            verifiedAdditional: [ReferenceObligation.Reference] = [],
            requiresAdditional: Bool = false,
            requiredReferences: [ReferenceObligation.Reference] = []
        ) -> Bool {
            let verified = profile.verifiedReferences
            let dateTime = verified.contains(occurredDateTime)
            guard requiredReferences.allSatisfy(verified.contains) else {
                return false
            }
            let remaining = verified.filter { $0 != recorded && $0 != occurredDateTime && !requiredReferences.contains($0) }
            let complete = remaining.count == verifiedAdditional.count && remaining.allSatisfy(verifiedAdditional.contains)
            return (complete || (!requiresAdditional && remaining.isEmpty))
                && dateTime == profile.inapplicableReferences.contains(occurredPeriod)
        }
    }

    struct DeviceAlternatives {
        let entryIndex: Int
        let references: [ReferenceObligation.Reference]

        fileprivate init(index: Int, plan: ConversionProvenanceValidation.RootAgentBindings) {
            entryIndex = index
            references = plan.nonDeviceTargets
        }

        func matches(
            _ profile: Profile,
            structure: StructuralProfileEvidence,
            rootAgent: ConversionProvenanceValidation.OccurrencePlan.Proof?
        ) -> Bool {
            guard let plan = GeneratedProfileValidation.activeConversionRootAgentBindings[profile.identity],
                  rootAgent?.references == [plan.aggregate.reference, plan.slice.reference],
                  references == plan.nonDeviceTargets,
                  let shape = GeneratedProfileValidation.activeConversionAgentShapes[profile.identity],
                  let indices = shape.bindingIndices(in: structure), indices.all == [0], indices.assembler == 0 else {
                return false
            }
            return !profile.findings.isEmpty && profile.findings.allSatisfy { $0.entryIndices == [entryIndex] }
        }
    }

    struct ConversionRoleReferences: Sendable {
        let rule: ProfileRuleIdentity
        let tableIndex: Int
        let binding: ReferenceObligation.Reference
        let datatype: ReferenceObligation.Reference

        func verified(
            by evidence: RequiredBindingProfileEvidence?, identity: [String]
        ) -> [ReferenceObligation.Reference] {
            guard let evidence, evidence.identity == identity,
                  evidence.inventorySHA256 == GeneratedProfileValidation.activeConversionCoverage,
                  !evidence.unresolvedRuleIDs.contains(rule.id), !evidence.notApplicableRuleIDs.contains(rule.id) else {
                return []
            }
            let findings = evidence.findings.filter { $0.ruleID == rule.id }
            guard findings.count == 1, let finding = findings.first, finding.fingerprint == rule.fingerprint,
                  finding.tableIndex == tableIndex, finding.field == "entity.role", finding.occurrences.count == 1,
                  let occurrence = finding.occurrences.first, occurrence.index == 0,
                  occurrence.parentIndices.isEmpty, occurrence.membership == .member,
                  occurrence.matchingCodingIndices.isEmpty, occurrence.unresolvedCodingIndices.isEmpty else {
                return []
            }
            return [binding, datatype]
        }
    }

    /// A target's scoped native result, independent of outstanding reference-profile conformance.
    package struct Target: Equatable, Sendable {
        package enum Status: Equatable, Sendable {
            case verified
            case missing
            case ambiguous
            case mismatched
            case unsupported
            case invalid
            case unresolved
        }

        package let location: String
        package let expectedProfiles: [String]
        package let entryIndex: Int?
        package let status: Status
    }

    /// Extensible binding evidence for the literal record-version copy at extension index zero.
    /// The containing profile edge locates the occurrence. Its profile conformance is evaluated separately.
    package struct RecordVersionIdentifierCopy: Equatable, Sendable {
        package let extensionIdentity: [String]
        package let bindingRule: ProfileRuleIdentity
        package let bindingReference: ReferenceObligation.Reference
        package let containingTypeRule: ProfileRuleIdentity
        package let containingProfileReference: ReferenceObligation.Reference

        fileprivate func located(in coverage: ProfileCoverage?) -> Self? {
            guard coverage?.unresolvedRuleIDs.contains(containingTypeRule.id) == true,
                  coverage?.unresolvedReferenceIDs.contains(containingProfileReference.id) == true else {
                return nil
            }
            return self
        }
    }

    package struct ProvenanceEvidence: Equatable, Sendable {
        package let entryIndex: Int
        package let profile: Profile?
        package let structure: StructuralProfileEvidence?
        package let requiredBindings: RequiredBindingProfileEvidence?
        package let scopedValidation: ProfileValidationResult.Outcome
        /// Unsupported conversion claims have no scoped target checks.
        package let supportsTargetInspection: Bool
        package let targets: [Target]
        package let referenceObligations: [ReferenceObligation]
        /// Available for an exact active conversion profile with compatible source evidence.
        package let activeCoverage: ProfileCoverage?
        package let recordVersionIdentifierCopy: RecordVersionIdentifierCopy?
    }
}


extension BundleRuleEvidence.Recorder {
    private struct ConversionEvidence {
        let structure: StructuralProfileEvidence?
        var proofs: BundleRuleEvidence.ActiveConversionProofs
        let time: BundleRuleEvidence.ConversionTimeReferences.Classification?
    }

    static func retractionProvenance(
        index: Int,
        root: [String: LosslessJSONValue],
        checked: RetractionProfileInspection.Checked?,
        outcome: ProfileValidationResult.Outcome
    ) -> BundleRuleEvidence.ProvenanceEvidence {
        // These exact rules were checked by validateRetraction and validateProvenanceKey.
        // The logical targets never constitute verified live reference targets.
        var verified = [
            ("grove-retraction-lifecycle-coding-1", [index]),
            ("grove-lifecycle-source-entity-1", [index]),
            ("grove-retraction-no-record-version-1", [index])
        ]
        let exactTargetExtensions = hasExactRetractionTargetExtensions(root)
        if exactTargetExtensions {
            verified.append(("grove-retraction-target-1", [index]))
        }
        // The graph already validates the source-record role, count and absent type.
        // Attribute its literal equality only when the original target and identity pairs agree.
        if exactTargetExtensions, let target = root["target"]?.array?.first?.object,
           let roleURL = Canonicals.retractionTargetRole.value?.url.absoluteString,
           target["extension"]?.array?.contains(where: { item in
               item.object?["url"]?.string?.utf8.elementsEqual(roleURL.utf8) == true
                   && item.object?["valueCode"]?.string?.utf8.elementsEqual("source-record".utf8) == true
           }) == true,
           let targetID = target["identifier"]?.object,
           let sourceID = root["entity"]?.array?.first?.object?["what"]?.object?["identifier"]?.object,
           ["system", "value"].allSatisfy({ field in
               guard let target = targetID[field]?.string, let source = sourceID[field]?.string else {
                   return false
               }
               return target.utf8.elementsEqual(source.utf8)
           }) {
            verified.append(("grove-retraction-source-record-target-1", [index]))
        }
        return .init(
            entryIndex: index,
            profile: checked?.evidence(verified: verified, entryIndices: [index]),
            structure: nil,
            requiredBindings: nil,
            scopedValidation: outcome,
            supportsTargetInspection: false,
            targets: [],
            referenceObligations: checked?.catalog?.referenceObligations ?? [],
            activeCoverage: nil,
            recordVersionIdentifierCopy: nil
        )
    }

    private static func hasExactRetractionTargetExtensions(_ root: [String: LosslessJSONValue]) -> Bool {
        guard let targets = root["target"]?.array, !targets.isEmpty,
              let roleURL = Canonicals.retractionTargetRole.value?.url.absoluteString,
              let nativeURL = Canonicals.retractionTargetNativeIdentifier.value?.url.absoluteString else {
            return false
        }
        return targets.allSatisfy { target in
            guard let extensions = target.object?["extension"]?.array else {
                return false
            }
            let urls = extensions.compactMap { $0.object?["url"]?.string }
            return urls.count == extensions.count
                && urls.filter { $0.utf8.elementsEqual(roleURL.utf8) }.count == 1
                && urls.filter { $0.utf8.elementsEqual(nativeURL.utf8) }.count <= 1
        }
    }

    static func provenance(
        index: Int,
        context: (entry: LosslessJSONValue, hasKnownEnvelope: Bool),
        root: [String: LosslessJSONValue],
        result: ProfileValidationResult,
        targetProofs: GraphTargetProfileProofs?,
        typed: Provenance? = nil
    ) -> BundleRuleEvidence.ProvenanceEvidence {
        let canonical = singleClaim(root)
        let selected = canonical.flatMap(BundleRuleAttributionCatalog.profile(canonical:))
        // The exact transform, source entity and opaque value are checked by ExchangeGraph.
        // The written role also has to be the known required R4 code. This is membership only.
        let hasKnownEntry = root["_resourceType"] == nil && root["_meta"] == nil
            && StructuralRuleEvaluator.modifierContextIsKnown(context.entry)
        let exactContext = hasKnownEntry && hasPinnedConversionContext(context, root: root)
        let baseStructure = selected.flatMap { conversionStructure(root, identity: $0.identity, exactContext: exactContext) }
        let requiredBindings = selected.flatMap { RequiredBindingEvaluator.evaluate(.object(root), profileIdentity: $0.identity) }
        var evidence = if exactContext, let selected {
            proveOccurrences(root, context: (context.entry, selected.identity), typed: typed, structure: baseStructure, bindings: requiredBindings)
        } else {
            ConversionEvidence(structure: baseStructure, proofs: .init(), time: nil)
        }
        let structure = evidence.structure
        if let typed, let structure, evidence.proofs.rootAgent != nil,
           let plan = GeneratedProfileValidation.activeConversionRootAgentBindings[structure.identity],
           let indices = GeneratedProfileValidation.activeConversionAgentShapes[structure.identity]?.bindingIndices(in: structure),
           indices.all == [0], indices.assembler == 0,
           targetProofs?.hasSoleAssemblerDevice(at: index, entry: context.entry, typed: typed) == true {
            evidence.proofs.deviceAlternatives = .init(index: index, plan: plan)
        }
        let profile = selected.map { selected in
            let references = exactContext
                ? provenanceReferences(root, identity: selected.identity, bindings: requiredBindings, evidence: evidence)
                : (verified: [], inapplicable: [])
            return BundleRuleEvidence.Profile(
                identity: selected.identity,
                effectiveRuleCount: selected.effectiveRuleCount,
                effectiveReferenceCount: selected.effectiveReferenceCount,
                findings: conversionFindings(root, selected: selected, structure: structure, index: index),
                inapplicableReferences: references.inapplicable,
                verifiedReferences: references.verified
            )
        }
        let coverage = hasKnownEntry
            ? Self.reconcile(
                profile: profile, structure: structure, bindings: requiredBindings, proofs: evidence.proofs
            )
            : nil
        return BundleRuleEvidence.ProvenanceEvidence(
            entryIndex: index,
            profile: profile,
            structure: structure,
            requiredBindings: requiredBindings,
            scopedValidation: result.outcome,
            supportsTargetInspection: canonical.map { GeneratedProvenanceValidation.observationTargets.keys.contains($0) } == true,
            targets: targetProofs?.provenanceTargets[index] ?? [],
            referenceObligations: selected?.referenceObligations ?? [],
            activeCoverage: coverage,
            recordVersionIdentifierCopy: evidence.proofs.version?.identifierCopy?.located(in: coverage)
        )
    }

    private static func conversionFindings(
        _ root: [String: LosslessJSONValue],
        selected: BundleRuleAttributionCatalog.Profile,
        structure: StructuralProfileEvidence?,
        index: Int
    ) -> [BundleRuleEvidence.Finding] {
        let role = root["entity"]?.array?.first?.object?["role"]?.string
        let canAttribute = root["implicitRules"] == nil && root["_implicitRules"] == nil && root["modifierExtension"] == nil
        var findings = [1478, 1479, 1694, 1770].compactMap { id in
            let roleMember = role == "source" && GeneratedProvenanceValidation.entityRoleCodes.contains("source")
            let verified = canAttribute && (id != 1694 || roleMember)
            return finding(selected, id, verified ? .verified : .unresolved, [index])
        }
        if let structure {
            for occurrence in ConversionProvenanceValidation.rolePatternOccurrences(in: root, structure: structure) {
                guard let fingerprint = selected.fingerprints[occurrence.ruleID] else { continue }
                findings.append(.init(
                    rule: .init(id: occurrence.ruleID, fingerprint: fingerprint),
                    status: .verified,
                    entryIndices: [index],
                    resourceLocation: occurrence.location
                ))
            }
        }
        return findings.sorted { $0.rule.id < $1.rule.id }
    }

    private static func proveOccurrences(
        _ root: [String: LosslessJSONValue],
        context: (entry: LosslessJSONValue, identity: [String]),
        typed: Provenance?,
        structure: StructuralProfileEvidence?,
        bindings: RequiredBindingProfileEvidence?
    ) -> ConversionEvidence {
        let entry = context.entry
        let source = logicalSourceProof(root, entry: entry, typed: typed, structure: structure)
        let sourceStructure = structure.map { source?.adding(to: $0) ?? $0 }
        let version = recordVersionProof(root, entry: entry, structure: sourceStructure, bindings: bindings)
        let versionStructure = sourceStructure.map { version?.adding(to: $0) ?? $0 }
        let activity = activityProof(root, entry: entry, typed: typed, structure: versionStructure, bindings: bindings)
        let activityStructure = versionStructure.map { activity?.adding(to: $0) ?? $0 }
        let rootAgent = rootAgentProof(root, entry: entry, typed: typed, structure: activityStructure, bindings: bindings)
        let rootAgentStructure = activityStructure.map { rootAgent?.adding(to: $0) ?? $0 }
        let time = GeneratedProfileValidation.activeConversionTimeReferences[context.identity]?.classify(
            root, structure: entry.object?["resource"] == .object(root) ? rootAgentStructure : nil
        )
        return ConversionEvidence(
            structure: rootAgentStructure.map { time?.proof?.adding(to: $0) ?? $0 },
            proofs: .init(source: source, version: version, activity: activity, rootAgent: rootAgent, time: time?.proof),
            time: time
        )
    }

    private static func logicalSourceProof(
        _ root: [String: LosslessJSONValue],
        entry: LosslessJSONValue,
        typed: Provenance?,
        structure: StructuralProfileEvidence?
    ) -> ConversionProvenanceValidation.LogicalSource.Proof? {
        guard let typed, let structure, let entry = entry.object,
              entry.keys.allSatisfy({ $0 == "resource" || $0 == "fullUrl" || $0 == "extension" }) else {
            return nil
        }
        return ConversionProvenanceValidation.LogicalSource.prove(root, typed: typed, structure: structure)
    }

    private static func recordVersionProof(
        _ root: [String: LosslessJSONValue],
        entry: LosslessJSONValue,
        structure: StructuralProfileEvidence?,
        bindings: RequiredBindingProfileEvidence?
    ) -> ConversionProvenanceValidation.OccurrencePlan.Proof? {
        guard let structure, let bindings, let members = entry.object, members.count == 3, members["fullUrl"]?.string != nil,
              members["resource"] == .object(root),
              let plan = GeneratedProfileValidation.activeConversionRecordVersions[structure.identity],
              ConversionProvenanceValidation.OccurrencePlan.hasNoBindingClaims(bindings, ruleIDs: plan.linkedRuleIDs) else {
            return nil
        }
        return ConversionProvenanceValidation.RecordVersionExtension.prove(in: members, structure: structure)
    }

    private static func activityProof(
        _ root: [String: LosslessJSONValue],
        entry: LosslessJSONValue,
        typed: Provenance?,
        structure: StructuralProfileEvidence?,
        bindings: RequiredBindingProfileEvidence?
    ) -> ConversionProvenanceValidation.OccurrencePlan.Proof? {
        guard let typed, let structure, let bindings, entry.object?["resource"] == .object(root),
              let plan = GeneratedProfileValidation.activeConversionActivities[structure.identity],
              ConversionProvenanceValidation.OccurrencePlan.hasNoBindingClaims(bindings, ruleIDs: plan.linkedRuleIDs) else {
            return nil
        }
        return ConversionProvenanceValidation.activityProof(in: root, typed: typed, structure: structure)
    }

    private static func rootAgentProof(
        _ root: [String: LosslessJSONValue],
        entry: LosslessJSONValue,
        typed: Provenance?,
        structure: StructuralProfileEvidence?,
        bindings: RequiredBindingProfileEvidence?
    ) -> ConversionProvenanceValidation.OccurrencePlan.Proof? {
        guard let typed, let structure, let bindings, entry.object?["resource"] == .object(root),
              let plan = GeneratedProfileValidation.activeConversionRootAgentBindings[structure.identity] else {
            return nil
        }
        return plan.prove(in: root, typed: typed, structure: structure, bindings: bindings)
    }

    private static func provenanceReferences(
        _ root: [String: LosslessJSONValue],
        identity: [String],
        bindings: RequiredBindingProfileEvidence?,
        evidence: ConversionEvidence
    ) -> (verified: [BundleRuleEvidence.ReferenceObligation.Reference], inapplicable: [BundleRuleEvidence.ReferenceObligation.Reference]) {
        let absence = GeneratedProfileValidation.activeConversionReferenceAbsenceGroups[identity] ?? []
        let role = GeneratedProfileValidation.activeConversionRoleReferences[identity]?.verified(by: bindings, identity: identity) ?? []
        let agent = evidence.structure.flatMap {
            GeneratedProfileValidation.activeConversionAgentShapes[identity]?.verifiedReferences(in: $0, identity: identity)
        } ?? []
        let inapplicable = absence.filter { $0.isAbsent(in: root) }.flatMap(\.references) + (evidence.time?.inapplicable ?? [])
            + (evidence.proofs.deviceAlternatives?.references ?? [])
        let verified = (evidence.time?.verified ?? []) + role + agent + evidence.proofs.references
        return (verified.sorted { $0.id < $1.id }, inapplicable.sorted { $0.id < $1.id })
    }

    private static func hasPinnedConversionContext(
        _ context: (entry: LosslessJSONValue, hasKnownEnvelope: Bool), root: [String: LosslessJSONValue]
    ) -> Bool {
        context.hasKnownEnvelope && context.entry.object?["_resource"] == nil
            && root["resourceType"]?.hasExactString("Provenance") == true
            && BundleRuleAttributionCatalog.inventorySHA256 == GeneratedProfileValidation.activeConversionCoverage
    }

    private static func conversionStructure(
        _ root: [String: LosslessJSONValue], identity: [String], exactContext: Bool
    ) -> StructuralProfileEvidence? {
        StructuralRuleEvaluator.evaluate(.object(root), profileIdentity: identity).map {
            exactContext ? ConversionProvenanceValidation.addPopulatedBounds(in: root, to: $0) : $0
        }
    }

    private static func reconcile(
        profile: BundleRuleEvidence.Profile?,
        structure: StructuralProfileEvidence?,
        bindings: RequiredBindingProfileEvidence?,
        proofs: BundleRuleEvidence.ActiveConversionProofs
    ) -> BundleRuleEvidence.ProfileCoverage? {
        guard let profile, let structure, let bindings else {
            return nil
        }
        return BundleRuleEvidence.reconcileActiveProvenance(profile: profile, structure: structure, bindings: bindings, proofs: proofs)
    }

    static func singleClaim(_ root: [String: LosslessJSONValue]) -> String? {
        let claims = BundleWrittenEntryChecks.claims(in: root)
        guard claims.count == 1 else {
            return nil
        }
        return claims[0]
    }
}
