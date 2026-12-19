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
package import Foundation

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
        /// Original collection indices for a selected slice bound.
        package let selectedOccurrenceIndices: [Int]

        init(
            rule: ProfileRuleIdentity,
            passed: Bool,
            occurrenceCount: Int,
            parentIndices: [Int],
            failedOccurrenceIndices: [Int],
            selectedOccurrenceIndices: [Int] = []
        ) {
            self.rule = rule
            self.passed = passed
            self.occurrenceCount = occurrenceCount
            self.parentIndices = parentIndices
            self.failedOccurrenceIndices = failedOccurrenceIndices
            self.selectedOccurrenceIndices = selectedOccurrenceIndices
        }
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
    package var complete: Bool { false }
    package var outcome: ProfileValidationResult.Outcome {
        findings.contains { !$0.passed } || invariantFindings.contains { !$0.passed } ? .invalid : .indeterminate
    }
}

/// Evidence tied to the original received Observation bytes and its selected profile closure.
package struct StructuralObservationEvidence: Equatable, Sendable {
    package let observationSHA256: Data
    package let profiles: [StructuralProfileEvidence]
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
        case minimum(Int), maximum(Int), booleanType, literalCode(String), identifierRolePattern
    }

    struct Rule: Sendable {
        let id: Int
        let canonicalRule: String
        let predicate: Predicate

        func identity(canonicalProfile: String) -> ProfileRuleIdentity {
            ProfileRuleIdentity.bound(id: id, canonicalRule: canonicalRule, canonicalProfile: canonicalProfile)
        }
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
            // Never count an empty, null or nested array placeholder as a FHIR occurrence.
            guard occurrences.allSatisfy({ (allowEmptyObjects && $0.object != nil) || Self.nonempty($0) }) else {
                return .unresolved
            }
            return .known(occurrences)
        }
    }

    struct Field: Sendable {
        let member: Member
        let parents: [Member]
        let identifierSliceBindingField: Int?
        let checks: [Rule]
        var name: String { member.name }
        var wireKind: WireKind { member.wireKind }

        init(
            name: String,
            repeating: Bool,
            wireKind: WireKind,
            parents: [Member] = [],
            identifierSliceBindingField: Int? = nil,
            checks: [Rule]
        ) {
            member = Member(name: name, repeating: repeating, wireKind: wireKind)
            self.parents = parents
            self.identifierSliceBindingField = identifierSliceBindingField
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

    private static let identitiesByCanonical = Dictionary(grouping: GeneratedProfileValidation.structuralProfiles.keys) { $0[1] }
    // Work is bounded per selected profile; a field that cannot be fully inspected defers.
    private static let occurrenceBudget = 4096

    /// Evaluates against the exact profile selected by the caller. The evaluator checks the resource type;
    /// responsibility for profile applicability (explicit, imposed or inherited) remains with the caller.
    package static func evaluate(_ written: LosslessJSONValue, profileIdentity: [String]) -> StructuralProfileEvidence? {
        guard let definition = GeneratedProfileValidation.structuralProfiles[profileIdentity],
              let nested = GeneratedProfileValidation.nestedStructuralProfiles[profileIdentity],
              let inherited = GeneratedProfileValidation.inheritedInvariantProfiles[profileIdentity],
              let root = written.object, root["resourceType"]?.string?.utf8.elementsEqual(definition.resourceType.utf8) == true,
              root["modifierExtension"] == nil, root["implicitRules"] == nil else {
            return nil
        }
        var findings: [StructuralProfileEvidence.Finding] = []
        var unresolved: [Int] = []
        var notApplicable: [Int] = []
        var remaining = occurrenceBudget
        for index in definition.fields {
            let field = GeneratedProfileValidation.structuralFields[index]
            guard case .known(let occurrences) = field.member.occurrences(in: root, remaining: &remaining) else {
                unresolved += field.checks.map(\.id)
                continue
            }
            let literalShape = occurrences.allSatisfy(field.wireKind.matches)
            for rule in field.checks {
                let identity = rule.identity(canonicalProfile: definition.canonicalIdentity)
                if let result = evaluate(rule.predicate, identity: identity, occurrences: occurrences, literalShape: literalShape) {
                    findings.append(result)
                } else {
                    unresolved.append(rule.id)
                }
            }
        }
        let nestedEvidence = collectNestedFields(nested, root: root, remaining: &remaining, canonicalProfile: definition.canonicalIdentity)
        findings += nestedEvidence.findings
        unresolved += nestedEvidence.unresolved
        notApplicable += nestedEvidence.notApplicable
        let invariants = InheritedInvariantEvaluator.evaluate(
            root, profile: inherited, canonicalIdentity: definition.canonicalIdentity, remaining: &remaining
        )
        let staticInvariants = StaticMobileInvariantEvaluator.evaluate(
            root, profileIdentity: profileIdentity, remaining: &remaining
        )
        return StructuralProfileEvidence(
            identity: profileIdentity,
            inventorySHA256: GeneratedProfileValidation.coverageSHA256,
            findings: findings,
            invariantFindings: invariants.findings + staticInvariants.findings,
            unresolvedRuleIDs: unresolved + invariants.unresolved + staticInvariants.unresolved,
            notApplicableRuleIDs: notApplicable + invariants.notApplicable,
            effectiveRuleCount: inherited.effectiveRuleCount,
            unmappedRuleCount: inherited.unmappedRuleCount - staticInvariants.findings.count - staticInvariants.unresolved.count,
            unresolvedReferenceCount: nested.unresolvedReferenceCount,
            requiredImposedProfiles: nested.requiredImposedProfiles,
            unresolvedProfileReferenceIDs: nested.unresolvedProfileReferenceIDs
        )
    }

    /// Scalar claims have already been recognized by the existing dispatch; imposed profiles are implicit.
    static func scalarEvidence(_ written: LosslessJSONValue, original: Data) -> StructuralObservationEvidence? {
        guard let root = written.object, let meta = root["meta"]?.object,
              meta["_profile"] == nil, meta["modifierExtension"] == nil,
              let (profile, adapter) = ScalarObservationProfileValidation.claim(in: root) else {
            return nil
        }
        let facts = profile.facts
        let adapterCanonical: String?
        switch adapter {
        case .mobile: adapterCanonical = nil
        case .healthKit: adapterCanonical = GeneratedProfileValidation.heartRate.healthKitProfile
        case .withings: adapterCanonical = GeneratedProfileValidation.heartRate.withingsProfile
        }
        let selected = [facts.mobileProfile] + facts.imposedProfiles + facts.inheritedProfiles + [adapterCanonical].compactMap { $0 }
        var profiles: [StructuralProfileEvidence] = []
        for canonical in selected {
            guard let candidates = identitiesByCanonical[canonical], candidates.count == 1,
                  let identity = candidates.first, let evidence = evaluate(written, profileIdentity: identity) else {
                return nil
            }
            profiles.append(evidence)
        }
        return StructuralObservationEvidence(observationSHA256: Data(SHA256.hash(data: original)), profiles: profiles)
    }

    static func evaluate(
        _ predicate: Predicate,
        identity: ProfileRuleIdentity,
        occurrences: [LosslessJSONValue],
        literalShape: Bool,
        parentIndices: [Int] = [],
        selectedOccurrenceIndices: [Int] = []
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
        case .identifierRolePattern:
            return nil  // This predicate is evaluated only under an exact slice selector.
        case .literalCode(let expected):
            guard count > 0, literalShape, occurrences.allSatisfy(Self.plainCode) else {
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
            failedOccurrenceIndices: failures,
            selectedOccurrenceIndices: selectedOccurrenceIndices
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
        let identifierSliceBindings: [Int]

        init(
            fields: [Int],
            effectiveRuleCount: Int,
            unmappedRuleCount: Int,
            unresolvedReferenceCount: Int,
            requiredImposedProfiles: [[String]],
            unresolvedProfileReferenceIDs: [Int],
            identifierSliceBindings: [Int] = []
        ) {
            self.fields = fields
            self.effectiveRuleCount = effectiveRuleCount
            self.unmappedRuleCount = unmappedRuleCount
            self.unresolvedReferenceCount = unresolvedReferenceCount
            self.requiredImposedProfiles = requiredImposedProfiles
            self.unresolvedProfileReferenceIDs = unresolvedProfileReferenceIDs
            self.identifierSliceBindings = identifierSliceBindings
        }
    }

    private struct NestedEvidence {
        var findings: [StructuralProfileEvidence.Finding] = []
        var unresolved: [Int] = []
        var notApplicable: [Int] = []
    }

    private static func collectNestedFields(
        _ nested: NestedProfile, root: [String: LosslessJSONValue], remaining: inout Int, canonicalProfile: String
    ) -> NestedEvidence {
        var result = NestedEvidence()
        var identifierPartition: IdentifierSlicePartition?
        for index in nested.fields {
            let field = GeneratedProfileValidation.nestedStructuralFields[index]
            let outcome: NestedResolution
            if let binding = field.identifierSliceBindingField {
                if identifierPartition == nil {
                    identifierPartition = IdentifierSlicePartition(
                        root: root, bindingFields: nested.identifierSliceBindings, remaining: &remaining
                    )
                }
                outcome = identifierPartition?.evaluate(
                    field, binding: binding, canonicalProfile: canonicalProfile, remaining: &remaining
                ) ?? .unresolved
            } else {
                outcome = evaluateNested(field, root: root, remaining: &remaining, canonicalProfile: canonicalProfile)
            }
            switch outcome {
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
        guard !parents.isEmpty else {
            return .notApplicable
        }
        var groups: [([Int], [LosslessJSONValue])] = []
        for parent in parents {
            guard case .known(let occurrences) = field.member.occurrences(in: parent.members, remaining: &remaining),
                  occurrences.allSatisfy(field.wireKind.matches) else {
                return .unresolved
            }
            groups.append((parent.indices, occurrences))
        }
        var findings: [StructuralProfileEvidence.Finding] = []
        for rule in field.checks {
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
