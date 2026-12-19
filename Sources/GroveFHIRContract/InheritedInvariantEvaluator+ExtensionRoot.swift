//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension InheritedInvariantEvaluator {
    struct ExtensionRootProfile: Sendable {
        let shape: Int
        let checks: [Rule]
        let unmappedRuleIDs: [Int]
        let unresolvedReferenceCount: Int
        let requiredImposedProfiles: [[String]]
        let unresolvedProfileReferenceIDs: [Int]
    }
}

extension StructuralRuleEvaluator {
    /// Evidence for an original Extension object whose exact profile the caller has selected.
    /// URL discrimination, placement, fixed values, child slices and host admission remain separate obligations.
    package static func evaluateExtension(
        _ written: LosslessJSONValue, profileIdentity: [String]
    ) -> StructuralProfileEvidence? {
        guard !Task.isCancelled, profileIdentity.count == 3,
              profileIdentity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let profile = GeneratedProfileValidation.inheritedExtensionRootProfiles[profileIdentity],
              let root = written.object, root["resourceType"] == nil, root["_resourceType"] == nil,
              !hasUnprovedModifierContext(root) else {
            return nil
        }
        let canonical = String(decoding: LosslessJSONValue.array(profileIdentity.map { .string($0) }).canonicalBytes(), as: UTF8.self)
        let occurrence = InheritedInvariantEvaluator.Occurrence(
            index: 0, members: root, hasValue: false, representation: .object, shape: profile.shape, typeCode: "Extension"
        )
        var remaining = 4096
        let result = InheritedInvariantEvaluator.evaluateOccurrences(
            [.init(indices: .init(), occurrence: occurrence)], checks: profile.checks, remaining: &remaining, detailed: true
        )
        guard !Task.isCancelled else {
            return nil
        }
        var findings: [InheritedInvariantFinding] = []
        var unresolved = profile.unmappedRuleIDs
        switch result {
        case .known(let outcomes):
            findings = outcomes.map { outcome in
                .init(
                    rule: .bound(id: outcome.rule.id, canonicalRule: outcome.rule.canonicalRule, canonicalProfile: canonical),
                    occurrenceIndices: outcome.indices.indices,
                    passed: outcome.passed
                )
            }
        case .unresolved:
            unresolved += profile.checks.map(\.id)
        }
        return .init(
            identity: profileIdentity,
            inventorySHA256: GeneratedProfileValidation.coverageSHA256,
            findings: [],
            invariantFindings: findings,
            unresolvedRuleIDs: unresolved.sorted(),
            notApplicableRuleIDs: [],
            effectiveRuleCount: profile.unmappedRuleIDs.count + profile.checks.count,
            unmappedRuleCount: profile.unmappedRuleIDs.count,
            unresolvedReferenceCount: profile.unresolvedReferenceCount,
            requiredImposedProfiles: profile.requiredImposedProfiles,
            unresolvedProfileReferenceIDs: profile.unresolvedProfileReferenceIDs
        )
    }
}
