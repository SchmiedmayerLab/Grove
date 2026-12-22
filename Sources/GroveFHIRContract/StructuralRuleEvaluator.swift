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
        /// Whole-field conditional witnesses report all located occurrences with an empty parent path.
        package let parentIndices: [Int]
        /// Literal predicates record every failed index. Collection bounds have no individual failing occurrence.
        package let failedOccurrenceIndices: [Int]
        /// Original collection indices for witnesses that identify individual positions.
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
    /// Rules with no applicable occurrence. Ordinary residual rules require complete parent absence.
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
        case minimum(Int), maximum(Int), unboundedMaximum, booleanType, literalCode(String), identifierRolePattern, primitiveType(String)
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
        let indices: AdmissionOccurrencePath
    }

    enum ParentResolution {
        case known([ParentOccurrence])
        case unresolved
    }

    enum NestedResolution {
        case findings([FieldOutcome])
        case notApplicable
        case unresolved
    }

    private static let identitiesByCanonical = Dictionary(grouping: GeneratedProfileValidation.structuralProfiles.keys) { $0[1] }
    // Work is bounded per selected profile; a field that cannot be fully inspected defers.
    static let occurrenceBudget = 4096

    static func hasUnprovedModifierContext(_ root: [String: LosslessJSONValue]) -> Bool {
        root["implicitRules"] != nil || root["_implicitRules"] != nil
            || root["modifierExtension"] != nil || root["_modifierExtension"] != nil
    }

    // Refuse modifiers even in component or extension subtrees before deriving negative findings.
    static func modifierContextIsKnown(_ written: LosslessJSONValue) -> Bool {
        var remaining = 4096
        return modifierContextIsKnown(written, remaining: &remaining)
    }

    private static func modifierContextIsKnown(_ written: LosslessJSONValue, remaining: inout Int) -> Bool {
        guard remaining > 0 else {
            return false
        }
        remaining -= 1
        if let object = written.object {
            return !hasUnprovedModifierContext(object)
                && object.values.allSatisfy { modifierContextIsKnown($0, remaining: &remaining) }
        }
        if let array = written.array {
            return array.allSatisfy { modifierContextIsKnown($0, remaining: &remaining) }
        }
        return true
    }

    /// Evaluates against the exact profile selected by the caller. The evaluator checks the resource type;
    /// responsibility for profile applicability (explicit, imposed or inherited) remains with the caller.
    package static func evaluate(_ written: LosslessJSONValue, profileIdentity: [String]) -> StructuralProfileEvidence? {
        guard profileIdentity.count == 3, profileIdentity.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 < 128 } }) else {
            return nil
        }
        if GeneratedProfileValidation.inheritedExtensionRootProfiles[profileIdentity] != nil {
            return evaluateExtension(written, profileIdentity: profileIdentity)
        }
        guard let definition = GeneratedProfileValidation.structuralProfiles[profileIdentity],
              let nested = GeneratedProfileValidation.nestedStructuralProfiles[profileIdentity],
              let inherited = GeneratedProfileValidation.inheritedInvariantProfiles[profileIdentity],
              let root = written.object, root["resourceType"]?.string?.utf8.elementsEqual(definition.resourceType.utf8) == true,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
            return nil
        }
        let present = GeneratedProfileValidation.presentCardinalityCoverageSHA256 == GeneratedProfileValidation.coverageSHA256
            ? GeneratedProfileValidation.presentCardinalityProfiles[profileIdentity] : nil
        let emptyProfile = GeneratedProfileValidation.emptyOccurrenceCoverageSHA256 == GeneratedProfileValidation.coverageSHA256
            ? GeneratedProfileValidation.emptyOccurrenceProfiles[profileIdentity] : nil
        let ordinary = GeneratedProfileValidation.ordinaryParentAbsenceProfiles[profileIdentity] != nil
        let identifierBounds = GeneratedProfileValidation.identifierRootBoundsCoverageSHA256 == GeneratedProfileValidation.coverageSHA256
            ? GeneratedProfileValidation.identifierRootBoundsProfiles[profileIdentity] : nil
        let identifierTypes = GeneratedProfileValidation.identifierValueTypesCoverageSHA256 == GeneratedProfileValidation.coverageSHA256
            ? GeneratedProfileValidation.identifierValueTypeProfiles[profileIdentity] : nil
        let systemType = GeneratedProfileValidation.observationIdentifierSystemCoverageSHA256 == GeneratedProfileValidation.coverageSHA256
            ? GeneratedProfileValidation.observationIdentifierSystemTypes[profileIdentity] : nil
        let needsModifierContext = present != nil || emptyProfile != nil || ordinary
            || identifierBounds != nil || identifierTypes != nil || systemType != nil
        let knownModifierContext = needsModifierContext && modifierContextIsKnown(written)
        let profile = DetailedProfile(
            identity: profileIdentity,
            direct: definition,
            nested: nested,
            inherited: inherited,
            knownModifierContext: knownModifierContext,
            identifierSystemType: systemType
        )
        let prior = collectDetailedEvidence(
            root,
            profile: profile,
            present: knownModifierContext ? present : nil,
            identifierBounds: knownModifierContext ? identifierBounds ?? [:] : [:],
            identifierValueTypes: knownModifierContext ? identifierTypes ?? [:] : [:]
        )
        return addConditionalEvidence(prior, root: root, profile: profile, emptyProfile: emptyProfile)
    }

    /// Scalar claims have already been recognized by the existing dispatch; imposed profiles are implicit.
    static func scalarEvidence(_ written: LosslessJSONValue, original: Data) -> StructuralObservationEvidence? {
        guard let root = written.object, let meta = root["meta"]?.object,
              meta["_profile"] == nil, meta["modifierExtension"] == nil,
              let (profile, adapter) = ScalarObservationProfile.claim(in: root) else {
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
}


extension StructuralRuleEvaluator {
    private struct DetailedProfile {
        let identity: [String]
        let direct: Profile
        let nested: NestedProfile
        let inherited: InheritedInvariantEvaluator.Profile
        let knownModifierContext: Bool
        let identifierSystemType: InheritedInvariantEvaluator.IdentifierSystemType?
    }

    private struct DetailedEvidence {
        var findings: [StructuralProfileEvidence.Finding] = []
        var invariants: [InheritedInvariantFinding] = []
        var unresolved: [Int] = []
        var absent: [Int] = []
        var conditionalBounds: [StructuralProfileEvidence.Finding] = []
        var presentTypes: [StructuralProfileEvidence.Finding] = []
        var unmapped: Int
    }

    private static func collectDetailedEvidence(
        _ root: [String: LosslessJSONValue],
        profile: DetailedProfile,
        present: PresentCardinality?,
        identifierBounds: [Int: [Int]],
        identifierValueTypes: [Int: Int]
    ) -> DetailedEvidence {
        var evidence = DetailedEvidence(unmapped: profile.inherited.unmappedRuleCount)
        var remaining = occurrenceBudget
        for index in profile.direct.fields {
            let field = GeneratedProfileValidation.structuralFields[index]
            let result = evaluateDirect(field, root: root, remaining: &remaining, detailed: true)
            evidence.findings += result.findings.map { $0.evidence(canonicalProfile: profile.direct.canonicalIdentity) }
            evidence.unresolved += result.unresolved
            if let count = result.presentCount, let ids = present?.direct[index] {
                evidence.conditionalBounds += presentCardinalityFindings(ids, count: count, canonicalProfile: profile.direct.canonicalIdentity)
            }
        }
        let nested = collectNestedEvidence(
            profile.nested, root: root, remaining: &remaining, canonicalProfile: profile.direct.canonicalIdentity
        )
        evidence.findings += nested.findings
        evidence.unresolved += nested.unresolved
        evidence.absent += nested.notApplicable
        let identifierSystemType = profile.knownModifierContext && root["_resourceType"] == nil && root["_meta"] == nil
            ? profile.identifierSystemType : nil
        let invariants = InheritedInvariantEvaluator.evaluate(
            root,
            profile: profile.inherited,
            canonicalIdentity: profile.direct.canonicalIdentity,
            remaining: &remaining,
            presentCardinality: present?.inherited ?? [:],
            identifierBounds: identifierBounds,
            identifierValueTypes: identifierValueTypes,
            identifierSystemType: identifierSystemType
        )
        let staticInvariants = StaticObservationPresenceEvaluator.evaluateAll(root, profileIdentity: profile.identity, remaining: &remaining)
        let containment = StaticDomainContainmentEvaluator.evaluate(root, profileIdentity: profile.identity, remaining: &remaining)
        evidence.invariants = invariants.findings + staticInvariants.findings + containment.findings
        evidence.unresolved += invariants.unresolved + staticInvariants.unresolved + containment.unresolved
        evidence.absent += invariants.notApplicable + staticInvariants.notApplicable + containment.notApplicable
        evidence.conditionalBounds += invariants.conditionalCardinalityFindings
        evidence.presentTypes += invariants.presentTypeFindings
        evidence.unmapped -= invariants.mappedIdentifiers + staticInvariants.mappedRuleCount + containment.mappedRuleCount
        return evidence
    }

    private static func addConditionalEvidence(
        _ prior: DetailedEvidence,
        root: [String: LosslessJSONValue],
        profile: DetailedProfile,
        emptyProfile: String?
    ) -> StructuralProfileEvidence {
        let priorIDs = Set(prior.findings.map { $0.rule.id } + prior.invariants.map { $0.rule.id } + prior.unresolved + prior.absent)
        let ordinaryAbsent = ordinaryParentAbsence(
            root: root, profileIdentity: profile.identity, nested: profile.nested, knownModifierContext: profile.knownModifierContext
        ).subtracting(priorIDs).sorted()
        var accounted = priorIDs.union(ordinaryAbsent)
        let conditionalBounds = prior.conditionalBounds.filter { accounted.insert($0.rule.id).inserted }
        let presentNodes = GeneratedProfileValidation.presentNodeCardinalityCoverageSHA256 == GeneratedProfileValidation.coverageSHA256
            && GeneratedProfileValidation.presentNodeCardinalityEmptyRosterSHA256 == GeneratedProfileValidation.emptyOccurrenceRosterSHA256
            && GeneratedProfileValidation.presentNodeCardinalityGuardedRosterSHA256 == GeneratedProfileValidation.guardedModifierAbsenceRosterSHA256
            ? GeneratedProfileValidation.presentNodeCardinalityProfiles[profile.identity] : nil
        let deviceLiterals = GeneratedProfileValidation.deviceLiteralCoverageSHA256 == GeneratedProfileValidation.coverageSHA256
            && GeneratedProfileValidation.deviceLiteralEmptyRosterSHA256 == GeneratedProfileValidation.emptyOccurrenceRosterSHA256
            && GeneratedProfileValidation.deviceLiteralGuardedRosterSHA256 == GeneratedProfileValidation.guardedModifierAbsenceRosterSHA256
            ? GeneratedProfileValidation.deviceLiteralProfiles[profile.identity] ?? [:] : [:]
        let empty = emptyOccurrenceEvidence(
            root: root,
            encoded: emptyProfile,
            canonicalProfile: profile.direct.canonicalIdentity,
            knownModifierContext: profile.knownModifierContext,
            accounted: &accounted,
            presentPlan: presentNodes,
            devicePlan: deviceLiterals
        )
        // Preserve existing conditional empty outcomes before admitting new present type evidence.
        let presentTypes = Task.isCancelled ? [] : prior.presentTypes.filter { accounted.insert($0.rule.id).inserted }
        let identifierSystemRule = profile.identifierSystemType?.rule.id
        let deferredSystem = identifierSystemRule.flatMap { accounted.insert($0).inserted ? $0 : nil }
        return StructuralProfileEvidence(
            identity: profile.identity,
            inventorySHA256: GeneratedProfileValidation.coverageSHA256,
            findings: prior.findings + conditionalBounds + empty.findings + presentTypes,
            invariantFindings: prior.invariants + empty.deviceInvariants,
            unresolvedRuleIDs: prior.unresolved + (deferredSystem.map { [$0] } ?? []),
            notApplicableRuleIDs: prior.absent + ordinaryAbsent + empty.notApplicable,
            effectiveRuleCount: profile.inherited.effectiveRuleCount,
            unmappedRuleCount: prior.unmapped - ordinaryAbsent.count - conditionalBounds.count
                - empty.mappedCount - presentTypes.count - (deferredSystem == nil ? 0 : 1),
            unresolvedReferenceCount: profile.nested.unresolvedReferenceCount,
            requiredImposedProfiles: profile.nested.requiredImposedProfiles,
            unresolvedProfileReferenceIDs: profile.nested.unresolvedProfileReferenceIDs
        )
    }
}

extension GeneratedProfileValidation.Cardinality {
    func admits(_ count: Int) -> Bool { count >= minimum && (maximum.map { count <= $0 } ?? true) }
}
