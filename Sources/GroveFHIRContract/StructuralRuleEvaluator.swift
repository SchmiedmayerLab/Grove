//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Exact inventory rule identity, shared with the typed scalar evidence.
package struct ProfileRuleIdentity: Equatable, Sendable {
    package let id: Int
    package let fingerprint: String

    static func bound(id: Int, canonicalRule: String, canonicalProfile: String) -> ProfileRuleIdentity {
        let canonical = "{\"profile\":\(canonicalProfile),\"rule\":\(canonicalRule)}"
        let fingerprint = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        return ProfileRuleIdentity(id: id, fingerprint: fingerprint)
    }
}

/// Structural checks against one explicitly selected effective resource profile.
package struct StructuralProfileEvidence: Equatable, Sendable {
    package struct Finding: Equatable, Sendable {
        package let rule: ProfileRuleIdentity
        package let passed: Bool
        package let occurrenceCount: Int
        /// Zero-based indices of each enclosing member occurrence; a singleton uses index zero.
        package let parentIndices: [Int]
        /// Literal predicates record every failed index. Collection bounds have no individual failing occurrence.
        package let failedOccurrenceIndices: [Int]
    }

    package let identity: [String]
    package let inventorySHA256: String
    package let findings: [Finding]
    package let invariantFindings: [InheritedInvariantFinding]
    package let unresolvedRuleIDs: [Int]
    /// A nested path whose complete ancestor collection is absent has no applicable parent occurrence.
    package let notApplicableRuleIDs: [Int]
    package let effectiveRuleCount: Int
    package let unmappedRuleCount: Int
    package let unresolvedReferenceCount: Int
    package let requiredImposedProfiles: [[String]]
    package let unresolvedProfileReferenceIDs: [Int]
    package var executedRuleCount: Int { Set(findings.map { $0.rule.id } + invariantFindings.map { $0.rule.id }).count }
}

/// Bounded traversal of already parsed direct and nested wire members. Unmapped rules and references remain unresolved.
package enum StructuralRuleEvaluator {
    enum WireKind: Sendable {
        case string, number, boolean, object

        func matches(_ value: LosslessJSONValue) -> Bool {
            switch (self, value) {
            case (.string, .string(let value)): !value.isEmpty
            case (.number, .number), (.boolean, .boolean): true
            case (.object, .object(let members)): !members.isEmpty && members["resourceType"] == nil
            default: false
            }
        }
    }

    enum Predicate: Equatable, Sendable {
        case minimum(Int), maximum(Int), booleanType, literalCode(String, allowsPressureCode: Bool = false)
    }

    struct Rule: Sendable {
        let id: Int
        let canonicalRule: String
        let predicate: Predicate

        func identity(canonicalProfile: String) -> ProfileRuleIdentity {
            ProfileRuleIdentity.bound(id: id, canonicalRule: canonicalRule, canonicalProfile: canonicalProfile)
        }
    }

    struct ComponentFixedCode: Sendable {
        let field: Int
        let rule: Rule
    }

    enum Occurrences {
        case known([LosslessJSONValue])
        case unresolved
    }

    struct Member: Sendable {
        let name: String
        let metadataName: String
        let repeating: Bool
        let wireKind: WireKind

        init(name: String, repeating: Bool, wireKind: WireKind) {
            self.name = name
            self.metadataName = "_" + name
            self.repeating = repeating
            self.wireKind = wireKind
        }

        private static func nonempty(_ value: LosslessJSONValue) -> Bool {
            switch value {
            case .array, .null: false
            case .object(let value): !value.isEmpty
            case .string(let value): !value.isEmpty
            case .number, .boolean: true
            }
        }

        func occurrences(
            in root: [String: LosslessJSONValue], remaining: inout Int, allowEmptyObjects: Bool = false
        ) -> Occurrences {
            guard root[metadataName] == nil else {
                return .unresolved
            }
            guard let raw = root[name] else {
                return .known([])
            }
            let occurrences: [LosslessJSONValue]
            if repeating {
                guard let array = raw.array, !array.isEmpty else {
                    return .unresolved
                }
                occurrences = array
            } else {
                guard raw.array == nil else {
                    return .unresolved
                }
                occurrences = [raw]
            }
            guard occurrences.count <= remaining else {
                return .unresolved
            }
            remaining -= occurrences.count
            // Invariant targets may inspect empty objects. Structural counting still defers them.
            guard occurrences.allSatisfy({ (allowEmptyObjects && $0.object != nil) || Self.nonempty($0) }) else {
                return .unresolved
            }
            return .known(occurrences)
        }
    }

    struct Field: Sendable {
        let member: Member
        let parents: [Member]
        let checks: [Rule]
        var name: String { member.name }
        var wireKind: WireKind { member.wireKind }

        init(name: String, repeating: Bool, wireKind: WireKind, parents: [Member] = [], checks: [Rule]) {
            member = Member(name: name, repeating: repeating, wireKind: wireKind)
            self.parents = parents
            self.checks = checks
        }
    }

    struct ParentOccurrence {
        let members: [String: LosslessJSONValue]
        let indices: [Int]
    }

    enum ParentResolution {
        case known([ParentOccurrence])
        case unresolved
    }

    enum NestedResolution {
        case findings([StructuralProfileEvidence.Finding])
        case notApplicable
        case unresolved
    }

    struct Profile: Sendable {
        let resourceType: String
        let canonicalIdentity: String
        let fields: [Int]
    }

    struct NestedProfile: Sendable {
        let fields: [Int]
        let effectiveRuleCount: Int
        let unmappedRuleCount: Int
        let unresolvedReferenceCount: Int
        let requiredImposedProfiles: [[String]]
        let unresolvedProfileReferenceIDs: [Int]
    }

    // Work is bounded per selected profile; a field that cannot be fully inspected defers.
    static let occurrenceBudget = 4096

    /// Evaluates against the exact profile selected by the caller. The evaluator checks the resource type;
    /// responsibility for profile applicability (explicit, imposed or inherited) remains with the caller.
    package static func evaluate(_ written: LosslessJSONValue, profileIdentity: [String]) -> StructuralProfileEvidence? {
        guard let definition = GeneratedProfileValidation.structuralProfiles[profileIdentity],
              let nested = GeneratedProfileValidation.nestedStructuralProfiles[profileIdentity],
              let inherited = GeneratedProfileValidation.inheritedInvariantProfiles[profileIdentity],
              let root = written.object, root["resourceType"]?.string?.utf8.elementsEqual(definition.resourceType.utf8) == true,
              !hasUnprovedModifierContext(root) else {
            return nil
        }
        var remaining = occurrenceBudget
        let direct = collectDirectFields(definition, root: root, remaining: &remaining)
        let nestedEvidence = collectNestedFields(nested, root: root, remaining: &remaining, canonicalProfile: definition.canonicalIdentity)
        let findings = direct.findings + nestedEvidence.findings
        let invariants = InheritedInvariantEvaluator.evaluate(
            root, profile: inherited, canonicalIdentity: definition.canonicalIdentity, remaining: &remaining
        )
        let unresolvedIDs = direct.unresolved + nestedEvidence.unresolved + invariants.unresolved
        let absentIDs = nestedEvidence.notApplicable + invariants.notApplicable
        let empty = conditionalEvidence(
            root: root,
            identity: profileIdentity,
            canonicalProfile: definition.canonicalIdentity,
            priorIDs: findings.map(\.rule.id) + invariants.findings.map(\.rule.id) + unresolvedIDs + absentIDs,
            remaining: &remaining
        )
        let staticInvariants = StaticMobileInvariantEvaluator.evaluate(
            root, profileIdentity: profileIdentity, remaining: &remaining
        )
        let staticMappedCount = staticInvariants.findings.count + staticInvariants.unresolved.count
        // Preserve the traversal budget available to the existing rule families.
        let fixedCodes = collectComponentFixedCodes(
            GeneratedProfileValidation.componentFixedCodes[profileIdentity] ?? [],
            root: root,
            modifierContextIsKnown: invariants.componentModifierContextIsKnown,
            canonicalProfile: definition.canonicalIdentity,
            remaining: &remaining
        )
        return StructuralProfileEvidence(
            identity: profileIdentity,
            inventorySHA256: GeneratedProfileValidation.coverageSHA256,
            findings: findings + empty.findings + fixedCodes.findings,
            invariantFindings: invariants.findings + staticInvariants.findings,
            unresolvedRuleIDs: unresolvedIDs + staticInvariants.unresolved + fixedCodes.unresolved,
            notApplicableRuleIDs: absentIDs + empty.notApplicable + fixedCodes.notApplicable,
            effectiveRuleCount: nested.effectiveRuleCount,
            unmappedRuleCount: inherited.unmappedRuleCount - empty.mappedCount - staticMappedCount,
            unresolvedReferenceCount: nested.unresolvedReferenceCount,
            requiredImposedProfiles: nested.requiredImposedProfiles,
            unresolvedProfileReferenceIDs: nested.unresolvedProfileReferenceIDs
        )
    }

    private static func evaluate(
        _ predicate: Predicate,
        identity: ProfileRuleIdentity,
        occurrences: [LosslessJSONValue],
        literalShape: Bool,
        parentIndices: [Int] = []
    ) -> StructuralProfileEvidence.Finding? {
        let count = occurrences.count
        let passed: Bool
        let failures: [Int]
        switch predicate {
        case .minimum(let bound):
            guard literalShape else {
                return nil
            }
            passed = count >= bound
            failures = []
        case .maximum(let bound):
            guard literalShape else {
                return nil
            }
            passed = count <= bound
            failures = []
        case .booleanType:
            guard count > 0 else {
                return nil
            }
            let mismatches = occurrences.indices.filter { !WireKind.boolean.matches(occurrences[$0]) }
            passed = mismatches.isEmpty
            failures = mismatches
        case let .literalCode(expected, allowsPressureCode):
            guard count > 0, literalShape, occurrences.allSatisfy({ value in
                Self.plainCode(value) || (allowsPressureCode && value.string?.utf8.elementsEqual("mm[Hg]".utf8) == true)
            }) else {
                return nil
            }
            let mismatches = occurrences.indices.filter { occurrences[$0].string?.utf8.elementsEqual(expected.utf8) != true }
            passed = mismatches.isEmpty
            failures = mismatches
        }
        return .init(
            rule: identity,
            passed: passed,
            occurrenceCount: count,
            parentIndices: parentIndices,
            failedOccurrenceIndices: failures
        )
    }

    private static func plainCode(_ occurrence: LosslessJSONValue) -> Bool {
        guard let value = occurrence.string, !value.isEmpty, value.utf8.prefix(257).count <= 256 else {
            return false
        }
        return value.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 46 || byte == 95 || byte == 45
        }
    }
}

extension StructuralRuleEvaluator {
    private struct FieldEvidence {
        var findings: [StructuralProfileEvidence.Finding] = []
        var unresolved: [Int] = []
        var notApplicable: [Int] = []
    }

    private static func collectDirectFields(
        _ profile: Profile, root: [String: LosslessJSONValue], remaining: inout Int
    ) -> FieldEvidence {
        var result = FieldEvidence()
        for index in profile.fields {
            let field = GeneratedProfileValidation.structuralFields[index]
            guard case .known(let occurrences) = field.member.occurrences(in: root, remaining: &remaining) else {
                result.unresolved += field.checks.map(\.id)
                continue
            }
            let literalShape = occurrences.allSatisfy(field.wireKind.matches)
            for rule in field.checks {
                let identity = rule.identity(canonicalProfile: profile.canonicalIdentity)
                if let outcome = evaluate(rule.predicate, identity: identity, occurrences: occurrences, literalShape: literalShape) {
                    result.findings.append(outcome)
                } else {
                    result.unresolved.append(rule.id)
                }
            }
        }
        return result
    }

    private static func collectNestedFields(
        _ nested: NestedProfile, root: [String: LosslessJSONValue], remaining: inout Int, canonicalProfile: String
    ) -> FieldEvidence {
        var result = FieldEvidence()
        for index in nested.fields {
            let field = GeneratedProfileValidation.nestedStructuralFields[index]
            switch evaluateNested(field, root: root, remaining: &remaining, canonicalProfile: canonicalProfile) {
            case .findings(let results):
                result.findings += results
            case .notApplicable:
                result.notApplicable += field.checks.map(\.id)
            case .unresolved:
                result.unresolved += field.checks.map(\.id)
            }
        }
        return result
    }

    private static func collectComponentFixedCodes(
        _ codes: [ComponentFixedCode],
        root: [String: LosslessJSONValue],
        modifierContextIsKnown: Bool,
        canonicalProfile: String,
        remaining: inout Int
    ) -> FieldEvidence {
        var result = FieldEvidence()
        for code in codes {
            let path = GeneratedProfileValidation.inheritedInvariantFields[code.field]
            let target = GeneratedProfileValidation.inheritedInvariantMembers[path.target]
            guard modifierContextIsKnown, let arm = target.arms.first,
                  case .known(let located) = InheritedInvariantEvaluator.locate(
                    path, root: root, remaining: &remaining, includeTarget: false
                  ) else {
                result.unresolved.append(code.rule.id)
                continue
            }
            let parents = located.map { ParentOccurrence(members: $0.occurrence.members, indices: $0.indices) }
            switch evaluateNested(
                member: arm.member, checks: [code.rule], parents: parents, remaining: &remaining, canonicalProfile: canonicalProfile
            ) {
            case .findings(let findings): result.findings += findings
            case .notApplicable: result.notApplicable.append(code.rule.id)
            case .unresolved: result.unresolved.append(code.rule.id)
            }
        }
        return result
    }

    private static func resolveParents(
        _ path: [Member], root: [String: LosslessJSONValue], remaining: inout Int
    ) -> ParentResolution {
        var current = [ParentOccurrence(members: root, indices: [])]
        for step in path {
            var next: [ParentOccurrence] = []
            for parent in current {
                guard case .known(let occurrences) = step.occurrences(in: parent.members, remaining: &remaining) else {
                    return .unresolved
                }
                for (index, occurrence) in occurrences.enumerated() {
                    guard step.wireKind.matches(occurrence), let object = occurrence.object,
                          object["modifierExtension"] == nil else {
                        return .unresolved
                    }
                    next.append(ParentOccurrence(members: object, indices: parent.indices + [index]))
                }
            }
            current = next
            if current.isEmpty {
                break
            }
        }
        return .known(current)
    }

    private static func evaluateNested(
        _ field: Field, root: [String: LosslessJSONValue], remaining: inout Int, canonicalProfile: String
    ) -> NestedResolution {
        guard case .known(let parents) = resolveParents(field.parents, root: root, remaining: &remaining) else {
            return .unresolved
        }
        return evaluateNested(
            member: field.member, checks: field.checks, parents: parents, remaining: &remaining, canonicalProfile: canonicalProfile
        )
    }

    private static func evaluateNested(
        member: Member, checks: [Rule], parents: [ParentOccurrence], remaining: inout Int, canonicalProfile: String
    ) -> NestedResolution {
        guard !parents.isEmpty else {
            return .notApplicable
        }
        var groups: [([Int], [LosslessJSONValue])] = []
        for parent in parents {
            guard case .known(let occurrences) = member.occurrences(in: parent.members, remaining: &remaining),
                  occurrences.allSatisfy(member.wireKind.matches) else {
                return .unresolved
            }
            groups.append((parent.indices, occurrences))
        }
        var findings: [StructuralProfileEvidence.Finding] = []
        for rule in checks {
            let identity = rule.identity(canonicalProfile: canonicalProfile)
            for (indices, occurrences) in groups {
                guard let outcome = evaluate(
                    rule.predicate,
                    identity: identity,
                    occurrences: occurrences,
                    literalShape: true,
                    parentIndices: indices
                ) else {
                    return .unresolved
                }
                findings.append(outcome)
            }
        }
        return .findings(findings)
    }
}
