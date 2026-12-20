//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension StructuralRuleEvaluator {
    struct OrdinaryTypePlan: Sendable {
        enum Kind: String, Sendable, Hashable {
            case identifier = "Identifier"
            case meta = "Meta"
            case concept = "CodeableConcept"
            case quantity = "Quantity"
            case dateTime
            case instant
        }

        struct Check: Sendable {
            let id: Int
            let child: Bool
            let invariant: Bool
        }

        let kind: Kind
        let checks: [Check]
    }

    /// The existing inherited reader has already checked direct child representation
    /// and lexical values. Only the restricted complete literal shape and nested Coding
    /// need an additional local proof, shared by root and named Identifier selections.
    struct OrdinaryTypeCache {
        private struct Key: Hashable {
            let member: String
            let index: Int
            let kind: OrdinaryTypePlan.Kind
        }

        private var proofs: [Key: Bool] = [:]
        private var plan: OrdinaryTypePlan?
        private var member = ""
        private var selectedSlice = false
        private var allProved = false
        var active: Bool { plan != nil }
        var remaining = StructuralRuleEvaluator.occurrenceBudget

        mutating func begin(_ index: Int?, field: InheritedInvariantEvaluator.Field) {
            plan = index.flatMap {
                GeneratedProfileValidation.ordinaryTypePlans.indices.contains($0) ? GeneratedProfileValidation.ordinaryTypePlans[$0] : nil
            }
            allProved = plan != nil
            if plan != nil {
                member = GeneratedProfileValidation.inheritedInvariantMembers[field.target].logical
                selectedSlice = field.identifierSliceBindingField != nil
            }
        }

        mutating func observe(_ located: InheritedInvariantEvaluator.Located) {
            if allProved, let plan {
                allProved = proves(located, member: member, kind: plan.kind)
            }
        }

        func recordIfProven(
            _ occurrences: [InheritedInvariantEvaluator.Located],
            outcomes: [InheritedInvariantEvaluator.FieldOutcome],
            remaining traversalRemaining: Int,
            canonicalProfile: String,
            into evidence: inout OrdinaryTypeEvidence
        ) {
            if allProved, let plan, !occurrences.isEmpty, traversalRemaining > 0, remaining > 0,
               !Task.isCancelled, outcomes.allSatisfy(\.passed) {
                evidence.record(plan, occurrences: occurrences, selectedSlice: selectedSlice, canonicalProfile: canonicalProfile)
            }
        }

        mutating func proves(
            _ located: InheritedInvariantEvaluator.Located, member: String, kind: OrdinaryTypePlan.Kind
        ) -> Bool {
            let occurrence = located.occurrence
            guard remaining > 0, !Task.isCancelled, located.indices.count == 1,
                  occurrence.typeCode == kind.rawValue else {
                return false
            }
            let key = Key(member: member, index: located.indices[0], kind: kind)
            if let cached = proofs[key] {
                return cached
            }
            let result: Bool
            if kind == .dateTime || kind == .instant {
                result = DeviceLiteralCache.charge(1, remaining: &remaining)
                    && occurrence.representation == .primitive && occurrence.hasValue && occurrence.members.isEmpty
            } else {
                result = occurrence.representation == .object && proveObject(occurrence.members, kind: kind)
            }
            proofs[key] = result
            return result
        }

        private mutating func proveObject(_ object: [String: LosslessJSONValue], kind: OrdinaryTypePlan.Kind) -> Bool {
            guard DeviceLiteralCache.charge(object.count + 1, remaining: &remaining) else {
                return false
            }
            switch kind {
            case .identifier:
                guard object.count == 3, let system = object["system"]?.string,
                      object["value"]?.string != nil, let type = object["type"],
                      InheritedInvariantEvaluator.literalAbsoluteURL(system) else {
                    return false
                }
                return DeviceLiteralCache.proveConcept(type, remaining: &remaining)
            case .meta:
                guard object.count == 1, let profiles = object["profile"]?.array, !profiles.isEmpty,
                      DeviceLiteralCache.charge(profiles.count, remaining: &remaining) else {
                    return false
                }
                return profiles.allSatisfy { $0.string.map(InheritedInvariantEvaluator.literalAbsoluteURL) == true }
            case .concept:
                return DeviceLiteralCache.proveConcept(.object(object), remaining: &remaining)
            case .quantity:
                guard object.count == 4, let system = object["system"]?.string,
                      object["value"] != nil, object["unit"]?.string != nil, object["code"]?.string != nil else {
                    return false
                }
                return InheritedInvariantEvaluator.literalAbsoluteURL(system)
            case .dateTime, .instant:
                return false
            }
        }
    }

    struct OrdinaryTypeEvidence {
        var findings: [StructuralProfileEvidence.Finding] = []
        var invariants: [InheritedInvariantFinding] = []

        mutating func record(
            _ plan: OrdinaryTypePlan,
            occurrences: [InheritedInvariantEvaluator.Located],
            selectedSlice: Bool,
            canonicalProfile: String
        ) {
            for check in plan.checks {
                guard let canonicalRule = GeneratedProfileValidation.ordinaryTypeRules[check.id] else {
                    continue
                }
                let rule = ProfileRuleIdentity.bound(id: check.id, canonicalRule: canonicalRule, canonicalProfile: canonicalProfile)
                if check.invariant {
                    for located in occurrences {
                        let indices = located.indices.indices
                        invariants.append(.init(rule: rule, occurrenceIndices: check.child ? indices + [0] : indices, passed: true))
                    }
                } else if check.child {
                    for located in occurrences {
                        findings.append(.init(
                            rule: rule, passed: true, occurrenceCount: 1, parentIndices: located.indices.indices, failedOccurrenceIndices: []
                        ))
                    }
                } else {
                    findings.append(.init(
                        rule: rule,
                        passed: true,
                        occurrenceCount: occurrences.count,
                        parentIndices: [],
                        failedOccurrenceIndices: [],
                        selectedOccurrenceIndices: selectedSlice ? occurrences.map { $0.indices[0] } : []
                    ))
                }
            }
        }

        /// Preserve all occurrences of a newly accounted rule, and earlier owners' outcomes.
        mutating func excludeAccounted(_ accounted: inout Set<Int>) -> Int {
            let ids = Set(findings.map(\.rule.id) + invariants.map(\.rule.id)).subtracting(accounted)
            findings = findings.filter { ids.contains($0.rule.id) }
            invariants = invariants.filter { ids.contains($0.rule.id) }
            accounted.formUnion(ids)
            return ids.count
        }
    }
}
