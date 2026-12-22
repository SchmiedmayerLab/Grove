//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

package struct SelectedSourceTypeHostEvidence: Sendable, Equatable {
    /// A binding evaluated under the exact Extension profile selected by one original host profile.
    package struct Selection: Sendable, Equatable {
        package let hostIdentity: [String]
        package let url: String
        package let evidence: RequiredBindingProfileEvidence
    }

    package let extensions: [Selection]
}

extension RequiredBindingProfileEvidence {
    package struct ChoiceApplicability: Sendable, Equatable {
        package struct ChoiceOccurrence: Sendable, Equatable {
            package let index: Int
            package let type: String
        }

        package let ruleID: Int
        package let fingerprint: String
        package let field: String
        package let occurrences: [ChoiceOccurrence]
        package let unresolved: Bool
    }
}

extension RequiredBindingEvaluator {
    struct SourceTypeExtensionPlan: Sendable {
        let identity: [String]
        let url: String
        let fieldIndex: Int
    }

    struct SourceTypeHost: Sendable {
        let resourceType: String
        let plans: [Int]
    }

    struct UCUMComponentApplicability: Sendable {
        let ruleID: Int
        let canonicalRule: String
        let choice: InheritedInvariantEvaluator.Member

        func evaluate(
            _ root: Object, canonicalProfile: String, remaining: inout Int
        ) -> RequiredBindingProfileEvidence.ChoiceApplicability {
            let rule = ProfileRuleIdentity.bound(id: ruleID, canonicalRule: canonicalRule, canonicalProfile: canonicalProfile)
            let member = StructuralRuleEvaluator.Member(name: "component", repeating: true, wireKind: .object)
            guard case .known(let components) = member.occurrences(in: root, remaining: &remaining) else {
                return .init(ruleID: rule.id, fingerprint: rule.fingerprint, field: "component.value[x]", occurrences: [], unresolved: true)
            }
            var occurrences: [RequiredBindingProfileEvidence.ChoiceApplicability.ChoiceOccurrence] = []
            var unresolved = false
            for (index, value) in components.enumerated() {
                guard member.wireKind.matches(value), let component = value.object, component["modifierExtension"] == nil,
                      case .known(let values) = choice.read(component, remaining: &remaining) else {
                    unresolved = true
                    continue
                }
                if values.isEmpty {
                    continue
                }
                guard values.count == 1, let type = values.first?.typeCode else {
                    unresolved = true
                    continue
                }
                occurrences.append(.init(index: index, type: type))
            }
            return .init(
                ruleID: rule.id, fingerprint: rule.fingerprint, field: "component.value[x]", occurrences: occurrences, unresolved: unresolved
            )
        }
    }

    /// Evaluate only the verified source-type Extension profile references selected by this host.
    /// Physical indices in the findings refer to the original host's extension array.
    /// A nil result leaves host selection or the written resource unresolved.
    package static func evaluateSourceTypeExtensions(
        _ written: LosslessJSONValue, hostIdentity: [String]
    ) -> SelectedSourceTypeHostEvidence? {
        guard hostIdentity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let host = GeneratedProfileValidation.requiredBindingSourceTypeHosts[hostIdentity],
              let root = written.object, root["resourceType"]?.string?.utf8.elementsEqual(host.resourceType.utf8) == true,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
            return nil
        }
        var remaining = 4096
        var selected: [SelectedSourceTypeHostEvidence.Selection] = []
        for index in host.plans {
            let plan = GeneratedProfileValidation.requiredBindingSourceTypePlans[index]
            let field = GeneratedProfileValidation.requiredBindingFields[plan.fieldIndex]
            guard let choice = field.sourceTypeExtensionChoice else {
                return nil
            }
            let canonical = String(decoding: LosslessJSONValue.array(plan.identity.map { .string($0) }).canonicalBytes(), as: UTF8.self)
            let rule = ProfileRuleIdentity.bound(id: field.ruleID, canonicalRule: field.canonicalRule, canonicalProfile: canonical)
            let table = GeneratedProfileValidation.requiredBindingTables[field.table]
            let result = ProviderExtension(url: plan.url, valueChoice: choice).evidence(
                in: root, table: table, remaining: &remaining, requiresValue: true
            )
            let unresolved = result.unresolved || result.values.contains { $0.membership == .unresolved }
            let findings: [RequiredBindingProfileEvidence.Finding] = result.values.isEmpty ? [] : [
                .init(ruleID: rule.id, fingerprint: rule.fingerprint, field: "valueCode", tableIndex: field.table, occurrences: result.values)
            ]
            let evidence = RequiredBindingProfileEvidence(
                identity: plan.identity,
                inventorySHA256: GeneratedProfileValidation.coverageSHA256,
                findings: findings,
                unresolvedRuleIDs: unresolved ? [rule.id] : [],
                notApplicableRuleIDs: result.values.isEmpty && !unresolved ? [rule.id] : [],
                choiceApplicability: []
            )
            selected.append(.init(hostIdentity: hostIdentity, url: plan.url, evidence: evidence))
        }
        return .init(extensions: selected)
    }

    static func collectSourceTypeFailures(
        _ root: Object, plans: [Int], remaining: inout Int, into failures: inout [AdmissionFailure]
    ) {
        guard let resourceType = root["resourceType"]?.string else {
            return
        }
        for index in plans {
            guard !Task.isCancelled else {
                return
            }
            let plan = GeneratedProfileValidation.requiredBindingSourceTypePlans[index]
            let field = GeneratedProfileValidation.requiredBindingFields[plan.fieldIndex]
            guard let choice = field.sourceTypeExtensionChoice else {
                continue
            }
            let table = GeneratedProfileValidation.requiredBindingTables[field.table]
            _ = ProviderExtension(url: plan.url, valueChoice: choice).inspect(
                in: root, table: table, remaining: &remaining, requiresValue: true
            ) { occurrence in
                if occurrence.membership == .nonmember {
                    failures.append(.init(ruleID: field.ruleID, location: "\(resourceType).extension[\(occurrence.index)].valueCode", kind: .binding))
                }
            }
        }
    }

    static func componentApplicability(
        _ root: Object,
        identity: [String],
        canonicalProfile: String,
        remaining: inout Int
    ) -> [RequiredBindingProfileEvidence.ChoiceApplicability] {
        guard let plan = GeneratedProfileValidation.requiredBindingUCUMApplicability[identity] else {
            return []
        }
        return [plan.evaluate(root, canonicalProfile: canonicalProfile, remaining: &remaining)]
    }
}
