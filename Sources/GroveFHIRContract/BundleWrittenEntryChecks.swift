//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation

/// Written occurrence checks needed in addition to the typed graph checks.
enum BundleWrittenEntryChecks {
    struct AbsentBranch: Sendable {
        enum Parent: Equatable, Sendable { case extensionRoot, identifier }
        let parent: Parent
        let member: String
        let zeroBounds: [ProfileRuleIdentity]
        let notApplicableRuleIDs: [Int]
        let references: [BundleRuleEvidence.ReferenceObligation.Reference]
    }

    struct RequiredLiteral: Sendable {
        let parent: AbsentBranch.Parent
        let member: String
        let typeCode: String
        let fixedValue: String?
        let rules: [ProfileRuleIdentity]
        let datatype: BundleRuleEvidence.ReferenceObligation.Reference?

        func matches(in members: [String: LosslessJSONValue]) -> Bool {
            guard members["_" + member] == nil, let written = members[member] else {
                return false
            }
            if let fixedValue, written.string?.utf8.elementsEqual(fixedValue.utf8) != true {
                return false
            }
            let arm = InheritedInvariantEvaluator.Arm(
                name: member, repeating: false, wireKind: .string, representation: .primitive, typeCode: typeCode, shape: nil
            )
            guard arm.provedPrimitiveValue(written) else {
                return false
            }
            if typeCode == "uri", datatype != nil, let text = written.string,
               text.hasPrefix("http://") || text.hasPrefix("https://") {
                return InheritedInvariantEvaluator.literalAbsoluteURL(text)
            }
            return true
        }
    }

    struct RoleType: Sendable {
        struct Binding: Sendable {
            let roles: Set<String>
            let rule: ProfileRuleIdentity
            let reference: BundleRuleEvidence.ReferenceObligation.Reference
            let identifier: BundleRuleEvidence.ReferenceObligation.Reference
            let extensionBase: BundleRuleEvidence.ReferenceObligation.Reference
            let envelope: BundleRuleEvidence.EntryKeyClosure
        }

        let shape: Int
        let invariant: InheritedInvariantEvaluator.Rule
        let rules: [ProfileRuleIdentity]
        let datatype: BundleRuleEvidence.ReferenceObligation.Reference
        let binding: Binding?

        init(
            shape: Int,
            invariant: InheritedInvariantEvaluator.Rule,
            rules: [ProfileRuleIdentity],
            datatype: BundleRuleEvidence.ReferenceObligation.Reference,
            binding: Binding? = nil
        ) {
            self.shape = shape
            self.invariant = invariant
            self.rules = rules
            self.datatype = datatype
            self.binding = binding
        }

        func matchingRole(in identifier: [String: LosslessJSONValue]) -> GroveIdentifierRole? {
            guard identifier["_type"] == nil,
                  let value = identifier["type"], let concept = value.object, concept.count == 1,
                  let coding = concept["coding"]?.array?.first?.object, coding.count == 2,
                  let role = RequiredBindingEvaluator.literalConceptDiscriminator(value),
                  role.system.utf8.elementsEqual(Canonicals.identifierRoleCodeSystemValue.utf8),
                  let typedRole = GroveIdentifierRole(rawValue: role.code) else {
                return nil
            }
            let occurrence = InheritedInvariantEvaluator.Occurrence(
                index: 0, members: concept, hasValue: false, representation: .object, shape: shape, typeCode: "CodeableConcept"
            )
            var remaining = 4096
            guard case .known(let outcomes) = InheritedInvariantEvaluator.evaluateOccurrences(
                [.init(indices: .init(), occurrence: occurrence)], checks: [invariant], remaining: &remaining, detailed: true
            ), outcomes.first?.passed == true else {
                return nil
            }
            return typedRole
        }
    }

    struct IdentifierPair: Hashable {
        let system: Data
        let value: Data
    }

    struct ExtensionOccurrence {
        fileprivate let offset: Int
        fileprivate let members: [String: LosslessJSONValue]

        var identifier: IdentifierPair? {
            guard members["extension"] == nil,
                  Set(members.keys.filter { $0.hasPrefix("value") || $0.hasPrefix("_value") }) == ["valueIdentifier"],
                  let identifier = members["valueIdentifier"]?.object,
                  identifier["_system"] == nil, identifier["_value"] == nil,
                  let system = identifier["system"]?.string, !system.isEmpty,
                  let value = identifier["value"]?.string, !value.isEmpty else {
                return nil
            }
            return IdentifierPair(system: Data(system.utf8), value: Data(value.utf8))
        }
    }

    struct EntryKeyEvidence {
        let offset: Int
        let structure: StructuralProfileEvidence
        let inapplicableReferences: [BundleRuleEvidence.ReferenceObligation.Reference]
        let verifiedReferences: [BundleRuleEvidence.ReferenceObligation.Reference]
    }

    static let entryKeyURL = Canonicals.entryKey.value?.url.absoluteString ?? ""
    private static let entryKeyProfile = ["org.grovealliance.fhir.mobile#0.10.0", entryKeyURL, "0.10.0"]

    /// Compares the original closed Identifier values. The caller establishes the allowed occurrence and profile.
    static func hasExactIdentifierCopy(
        _ copy: LosslessJSONValue?, of key: LosslessJSONValue?, codingSystem: String, code: String
    ) -> Bool {
        guard let original = closedIdentifier(key, codingSystem: codingSystem, code: code),
              let repeated = closedIdentifier(copy, codingSystem: codingSystem, code: code),
              repeated.system.utf8.elementsEqual(original.system.utf8),
              repeated.value.utf8.elementsEqual(original.value.utf8) else {
            return false
        }
        return InheritedInvariantEvaluator.literalAbsoluteURL(original.system)
            && original.value.utf8.prefix(257).count <= 256
            && ExchangeIdentity.isCanonicalOpaqueIdentifierValue(original.value)
    }

    private static func closedIdentifier(
        _ written: LosslessJSONValue?, codingSystem: String, code: String
    ) -> (system: String, value: String)? {
        guard let identifier = written?.object, identifier.count == 3,
              let system = identifier["system"]?.string, let value = identifier["value"]?.string,
              let type = identifier["type"]?.object, type.count == 1,
              let codings = type["coding"]?.array, codings.count == 1,
              let coding = codings.first?.object, coding.count == 2,
              coding["system"]?.hasExactString(codingSystem) == true,
              coding["code"]?.hasExactString(code) == true else {
            return nil
        }
        return (system, value)
    }

    static func claims(in resource: [String: LosslessJSONValue]) -> [String] {
        guard let meta = resource["meta"]?.object,
              meta["_profile"] == nil,
              let values = meta["profile"]?.array, !values.isEmpty else {
            return []
        }
        // Primitive metadata can describe an additional occurrence without a value.
        // Only a complete array of concrete canonicals supports this positive proof.
        let claims = values.compactMap(\.string)
        guard claims.count == values.count, claims.allSatisfy({ !$0.isEmpty }),
              Set(claims.map { Data($0.utf8) }).count == claims.count else {
            return []
        }
        return claims
    }

    /// Establishes the minimal Meta shape for the already resolved active Bundle profile.
    static func hasProfileOnlyMeta(in root: [String: LosslessJSONValue], canonical: String) -> Bool {
        guard !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
              root["_meta"] == nil, root["meta"]?.object?.count == 1 else {
            return false
        }
        let profiles = claims(in: root)
        return profiles.count == 1 && profiles[0].utf8.elementsEqual(canonical.utf8)
    }

    /// Checks only the base R4 Resource fields of an original, already decoded entry resource.
    static func hasBaseResourceFields(in root: [String: LosslessJSONValue], checkedTypes: [String?]) -> Bool {
        guard root["_entry"] == nil, !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
              let entries = root["entry"]?.array, !entries.isEmpty, entries.count == checkedTypes.count else {
            return false
        }
        return zip(entries, checkedTypes).allSatisfy { entry, checkedType in
            guard let entry = entry.object, entry["_resource"] == nil,
                  !StructuralRuleEvaluator.hasUnprovedModifierContext(entry),
                  let resource = entry["resource"]?.object, let writtenType = resource["resourceType"]?.string,
                  let checkedType, writtenType.utf8.elementsEqual(checkedType.utf8),
                  resource["_resourceType"] == nil, resource["id"] == nil, resource["_id"] == nil,
                  resource["language"] == nil, resource["_language"] == nil, resource["_meta"] == nil,
                  !StructuralRuleEvaluator.hasUnprovedModifierContext(resource) else {
                return false
            }
            guard let meta = resource["meta"] else {
                return true
            }
            guard meta.object?.count == 1 else {
                return false
            }
            let profiles = claims(in: resource)
            return !profiles.isEmpty && profiles.allSatisfy(InheritedInvariantEvaluator.literalAbsoluteURL)
        }
    }

    /// The exact direct profile modes in the pinned exchange catalog.
    static func matchesMode(_ claims: [String], type: String) -> Bool {
        let modes: [[String]]
        switch type {
        case "DocumentReference":
            modes = ProfileClaims.documentProfileModes.map { ExchangeGraph.canonicalStrings($0.profiles) }
        case "Device":
            modes = ProfileClaims.deviceProfileModes.map { ExchangeGraph.canonicalStrings($0.profiles) }
        case "QuestionnaireResponse":
            modes = ProfileClaims.questionnaireResponseProfileModes.map { ExchangeGraph.canonicalStrings($0.profiles) }
        case "Provenance":
            modes = ExchangeGraph.canonicalStrings(ProfileClaims.activeProvenanceProfiles).map { [$0] }
        default:
            guard let expected = ProfileClaims.adapterOnlyOutputProfiles[type] else {
                return false
            }
            modes = [ExchangeGraph.canonicalStrings([expected])]
        }
        let written = Set(claims.map { Data($0.utf8) })
        return modes.contains { mode in
            mode.count == claims.count && Set(mode.map { Data($0.utf8) }) == written
        }
    }

    static func occurrence(in members: [String: LosslessJSONValue], url: String) -> ExtensionOccurrence? {
        guard !url.isEmpty, let extensions = members["extension"]?.array else {
            return nil
        }
        var match: ExtensionOccurrence?
        for (offset, item) in extensions.enumerated() {
            guard let object = item.object, let writtenURL = object["url"]?.string, !writtenURL.isEmpty else {
                return nil
            }
            // FHIRPath extension(url) compares the written primitive value, independent of _url metadata.
            if writtenURL.utf8.elementsEqual(url.utf8) {
                guard match == nil else {
                    return nil
                }
                match = ExtensionOccurrence(offset: offset, members: object)
            }
        }
        return match
    }
}

extension BundleWrittenEntryChecks {
    private struct EntryKeyFields {
        private let root: [String: LosslessJSONValue]
        private let identifierValue: LosslessJSONValue?
        let unresolved: Set<Int>

        private var invariants: [InheritedInvariantFinding]
        private var findings: [StructuralProfileEvidence.Finding] = []
        private var absent: [Int] = []
        private var inapplicableReferences: [BundleRuleEvidence.ReferenceObligation.Reference] = []
        private var verifiedReferences: [BundleRuleEvidence.ReferenceObligation.Reference] = []

        init(root: [String: LosslessJSONValue], structure: StructuralProfileEvidence) {
            self.root = root
            let valueMembers = Set(root.keys.filter { $0.hasPrefix("value") || $0.hasPrefix("_value") })
            self.identifierValue = valueMembers == ["valueIdentifier"] ? root["valueIdentifier"] : nil
            self.unresolved = Set(structure.unresolvedRuleIDs)
            self.invariants = structure.invariantFindings
        }

        mutating func record(_ rule: ProfileRuleIdentity, count: Int = 1, parentIndices: [Int]) {
            findings.append(.init(rule: rule, passed: true, occurrenceCount: count, parentIndices: parentIndices, failedOccurrenceIndices: []))
        }

        mutating func checkAbsentBranches() {
            for branch in GeneratedProfileValidation.exchangeEntryKeyAbsenceGroups {
                let members = branch.parent == .extensionRoot ? root : identifierValue?.object
                let parentIndices = branch.parent == .extensionRoot ? [] : [0]
                guard let members, members[branch.member] == nil, members["_" + branch.member] == nil else { continue }
                for rule in branch.zeroBounds where unresolved.contains(rule.id) {
                    record(rule, count: 0, parentIndices: parentIndices)
                }
                absent += branch.notApplicableRuleIDs.filter(unresolved.contains)
                inapplicableReferences += branch.references
            }
        }

        mutating func checkLiterals() {
            for literal in GeneratedProfileValidation.exchangeEntryKeyLiterals {
                let members = literal.parent == .extensionRoot ? root : identifierValue?.object
                let parentIndices = literal.parent == .extensionRoot ? [] : [0]
                guard let members, literal.matches(in: members) else { continue }
                if let datatype = literal.datatype, literal.rules.allSatisfy({ unresolved.contains($0.id) }) {
                    verifiedReferences.append(datatype)
                }
                for rule in literal.rules where unresolved.contains(rule.id) {
                    record(rule, parentIndices: parentIndices)
                }
            }
        }

        mutating func checkRole(_ roleType: RoleType, profileIdentity: [String], inBundleEntry: Bool) {
            guard let identifier = identifierValue?.object, unresolved.contains(roleType.invariant.id),
                  roleType.rules.allSatisfy({ unresolved.contains($0.id) }),
                  let role = roleType.matchingRole(in: identifier) else {
                return
            }
            let canonical = String(decoding: LosslessJSONValue.array(profileIdentity.map { .string($0) }).canonicalBytes(), as: UTF8.self)
            invariants.append(.init(
                rule: .bound(id: roleType.invariant.id, canonicalRule: roleType.invariant.canonicalRule, canonicalProfile: canonical),
                occurrenceIndices: [0, 0],
                passed: true
            ))
            for rule in roleType.rules {
                record(rule, parentIndices: [0])
            }
            verifiedReferences.append(roleType.datatype)
            if inBundleEntry, let binding = roleType.binding,
               unresolved.contains(binding.rule.id), binding.roles.contains(role.rawValue) {
                record(binding.rule, parentIndices: [0])
                verifiedReferences.append(binding.reference)
            }
        }

        mutating func checkIdentifierChoice(binding: RoleType.Binding?) {
            let childDatatypes = GeneratedProfileValidation.exchangeEntryKeyIdentifierChildDatatypes
            // The choice selection exposes one original Identifier. These complete
            // child witnesses provide its structural type and a nonempty value.
            guard let identifier = identifierValue?.object, identifier.count == childDatatypes.count,
                  childDatatypes.isSubset(of: verifiedReferences.map(\.id)) else {
                return
            }
            for rule in GeneratedProfileValidation.exchangeEntryKeyIdentifierChoice where unresolved.contains(rule.id) {
                record(rule, parentIndices: [])
            }
            if let binding, verifiedReferences.contains(binding.reference) {
                // The three original Identifier fields have typed witnesses and the type has its binding witness.
                // The closed Extension has just its required URL and this proved Identifier choice.
                verifiedReferences.append(binding.identifier)
                if root.count == 2, root["url"]?.string?.utf8.elementsEqual(entryKeyURL.utf8) == true {
                    verifiedReferences.append(binding.extensionBase)
                }
            }
        }

        func merging(into structure: StructuralProfileEvidence, at offset: Int) -> EntryKeyEvidence {
            let mapped = Set(findings.map(\.rule.id) + invariants.map(\.rule.id).filter(unresolved.contains) + absent)
            let references = inapplicableReferences.sorted { $0.id < $1.id }
            guard !mapped.isEmpty else {
                return EntryKeyEvidence(offset: offset, structure: structure, inapplicableReferences: references, verifiedReferences: [])
            }
            let updated = StructuralProfileEvidence(
                identity: structure.identity,
                inventorySHA256: structure.inventorySHA256,
                findings: structure.findings + findings,
                invariantFindings: invariants,
                unresolvedRuleIDs: structure.unresolvedRuleIDs.filter { !mapped.contains($0) },
                notApplicableRuleIDs: structure.notApplicableRuleIDs + absent,
                effectiveRuleCount: structure.effectiveRuleCount,
                unmappedRuleCount: structure.unmappedRuleCount - mapped.count,
                unresolvedReferenceCount: structure.unresolvedReferenceCount,
                requiredImposedProfiles: structure.requiredImposedProfiles,
                unresolvedProfileReferenceIDs: structure.unresolvedProfileReferenceIDs
            )
            return EntryKeyEvidence(
                offset: offset,
                structure: updated,
                inapplicableReferences: references,
                verifiedReferences: verifiedReferences.sorted { $0.id < $1.id }
            )
        }
    }

    private static func matchesEntryKey(_ object: [String: LosslessJSONValue]) -> Bool {
        !entryKeyURL.isEmpty && object["url"]?.string?.utf8.elementsEqual(entryKeyURL.utf8) == true
    }

    /// Runs the generated Extension rules only for the originally selected key occurrence.
    static func entryKeyStructure(
        in entry: [String: LosslessJSONValue], occurrence: ExtensionOccurrence? = nil, inBundleEntry: Bool = false
    ) -> EntryKeyEvidence? {
        guard !StructuralRuleEvaluator.hasUnprovedModifierContext(entry), entry["_extension"] == nil,
              let selected = occurrence ?? Self.occurrence(in: entry, url: entryKeyURL),
              matchesEntryKey(selected.members) else {
            return nil
        }
        let item = LosslessJSONValue.object(selected.members)
        guard StructuralRuleEvaluator.modifierContextIsKnown(item),
              let structure = StructuralRuleEvaluator.evaluateExtension(item, profileIdentity: entryKeyProfile) else {
            return nil
        }
        guard structure.identity == entryKeyProfile,
              structure.inventorySHA256 == GeneratedProfileValidation.exchangeEnvelopeCoverageSHA256 else {
            return EntryKeyEvidence(offset: selected.offset, structure: structure, inapplicableReferences: [], verifiedReferences: [])
        }

        var fields = EntryKeyFields(root: selected.members, structure: structure)
        let context = GeneratedProfileValidation.exchangeEntryKeyContext
        if inBundleEntry, fields.unresolved.contains(context.id) {
            fields.record(context, parentIndices: [])
        }
        fields.checkAbsentBranches()
        fields.checkLiterals()
        let roleType = GeneratedProfileValidation.exchangeEntryKeyRoleType
        fields.checkRole(roleType, profileIdentity: structure.identity, inBundleEntry: inBundleEntry)
        fields.checkIdentifierChoice(binding: roleType.binding)
        return fields.merging(into: structure, at: selected.offset)
    }

    /// Checks decidable faults in the literal entry key even when ModelsR4 cannot decode its value.
    static func entryKeyFailure(_ written: LosslessJSONValue, at index: Int) -> ProducerDiagnostic? {
        guard !entryKeyURL.isEmpty, let entry = written.object,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(entry), let extensions = entry["extension"]?.array else {
            return nil
        }
        for (offset, item) in extensions.enumerated() {
            guard let members = item.object,
                  members["_url"].map({ $0.object != nil }) ?? true,
                  matchesEntryKey(members),
                  let identifier = members["valueIdentifier"]?.object else {
                continue
            }
            let nested = members["extension"]?.array?.isEmpty == false
            let invalidPrimitive = switch identifier["value"] {
            case nil, .null, .string: false
            default: true
            }
            guard nested || invalidPrimitive, StructuralRuleEvaluator.modifierContextIsKnown(item) else { continue }
            let location = "Bundle.entry[\(index)].extension[\(offset)]"
            if invalidPrimitive {
                return .init(
                    code: "profile.generated-structural",
                    reason: "FHIR Identifier.value must be a string",
                    location: location + ".valueIdentifier.value"
                )
            }
            if let evidence = StructuralRuleEvaluator.evaluateExtension(item, profileIdentity: entryKeyProfile),
               let rule = GeneratedProfileValidation.inheritedExtensionRootProfiles[entryKeyProfile]?.checks.first(where: {
                   if case .extensionXOR = $0.predicate {
                       return true
                   }
                   return false
               }),
               evidence.invariantFindings.contains(where: { $0.rule.id == rule.id && !$0.passed }) {
                return .init(code: "ext-1", reason: "An Extension cannot contain both nested extensions and a value", location: location)
            }
        }
        return nil
    }
}
