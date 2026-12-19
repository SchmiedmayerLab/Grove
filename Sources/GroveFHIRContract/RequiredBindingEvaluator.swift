//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Evidence for required bindings on one explicitly selected effective profile.
/// Successful membership is only one obligation, so it cannot qualify native admission.
package struct RequiredBindingProfileEvidence: Sendable, Equatable {
    package enum Membership: Sendable, Equatable {
        case member
        case nonmember
        case unresolved
    }

    package struct Occurrence: Sendable, Equatable {
        /// Zero-based field occurrence, or original identifier or component array index for a nested binding.
        package let index: Int
        package let membership: Membership
        /// A required CodeableConcept binding needs at least one member Coding per occurrence.
        package let matchingCodingIndices: [Int]
        package let unresolvedCodingIndices: [Int]
    }

    package struct Finding: Sendable, Equatable {
        package let ruleID: Int
        package let fingerprint: String
        package let field: String
        /// Index of the exact ValueSet and CodeSystem identities in requiredBindingCoverage.tables.
        package let tableIndex: Int
        package let occurrences: [Occurrence]
    }

    package let identity: [String]
    package let inventorySHA256: String
    package let findings: [Finding]
    package let unresolvedRuleIDs: [Int]
    /// Obligations with a fully proved absence of applicable literal occurrences.
    package let notApplicableRuleIDs: [Int]
    /// Applicability evidence only; selected values still require membership proof.
    package let choiceApplicability: [ChoiceApplicability]
    package var complete: Bool { false }
    package var outcome: ProfileValidationResult.Outcome {
        findings.contains { $0.occurrences.contains { $0.membership == .nonmember } } ? .invalid : .indeterminate
    }
}

/// Bounded, opt-in membership checks against already parsed original FHIR JSON.
/// The caller selects an applicable profile. Other constraints and unsupported binding occurrences remain unresolved.
package enum RequiredBindingEvaluator {
    typealias Membership = RequiredBindingProfileEvidence.Membership
    typealias Occurrence = RequiredBindingProfileEvidence.Occurrence
    typealias Object = [String: LosslessJSONValue]

    enum Kind: Sendable {
        case code, coding, concept
    }

    struct Table: Sendable {
        private let system: String
        private let versions: Set<Data>
        private let allowsImplicitVersion: Bool
        private let codes: Set<Data>

        init(system: String, versions: [String], allowsImplicitVersion: Bool, codes: [String]) {
            self.system = system
            self.versions = Set(versions.map { Data($0.utf8) })
            self.allowsImplicitVersion = allowsImplicitVersion
            self.codes = Set(codes.map { Data($0.utf8) })
        }

        fileprivate static func validCode(_ code: String) -> Bool {
            let bytes = code.utf8
            return !bytes.isEmpty && bytes.count <= 256 && bytes.first != 32 && bytes.last != 32
                && bytes.allSatisfy { $0 >= 32 && $0 != 127 } && !code.contains("  ")
        }

        fileprivate static func literalCoding(_ object: Object) -> Bool {
            guard Set(object.keys).isSubset(of: ["id", "system", "version", "code", "display", "userSelected"]) else {
                return false
            }
            return object.allSatisfy { key, value in
                if key == "userSelected" {
                    if case .boolean = value {
                        return true
                    }
                    return false
                }
                return value.string?.isEmpty == false
            }
        }

        func primitive(_ value: LosslessJSONValue) -> Membership {
            guard let code = value.string, Self.validCode(code) else {
                return .unresolved
            }
            return codes.contains(Data(code.utf8)) ? .member : .nonmember
        }

        func coding(_ value: LosslessJSONValue) -> Membership {
            guard let coding = value.object,
                  Self.literalCoding(coding),
                  let system = coding["system"]?.string, !system.isEmpty, system.utf8.count <= 1024,
                  let code = coding["code"]?.string, Self.validCode(code) else {
                return .unresolved
            }
            // A known literal Coding in another system cannot belong to this closed single-system ValueSet.
            guard system.utf8.elementsEqual(self.system.utf8) else {
                return .nonmember
            }
            if let version = coding["version"] {
                guard let written = version.string, !written.isEmpty, written.utf8.count <= 256,
                      versions.contains(Data(written.utf8)) else {
                    return .unresolved
                }
            } else if !allowsImplicitVersion {
                return .unresolved
            }
            return codes.contains(Data(code.utf8)) ? .member : .nonmember
        }
    }

    struct Field: Sendable {
        let name: String
        let metadataName: String
        let kind: Kind
        let repeating: Bool
        let table: Int
        let ruleID: Int
        let identifierSlice: IdentifierSlice?
        let componentDataAbsentReason: Bool
        let componentAbsencePartition: ComponentAbsencePartition?
        let componentSlice: ComponentSlice?
        let rootValueChoice: InheritedInvariantEvaluator.Member?
        let identifierAggregate: Bool
        let quantityComparatorChoice: InheritedInvariantEvaluator.Member?
        let providerExtension: ProviderExtension?
        let sourceTypeExtensionChoice: InheritedInvariantEvaluator.Member?
        let canonicalRule: String

        fileprivate var diagnosticPath: String {
            if let identifierSlice {
                return "identifier:\(identifierSlice.name).use"
            }
            if let componentSlice {
                return "component:\(componentSlice.name).\(name)"
            }
            if identifierAggregate {
                return "identifier.use"
            }
            if quantityComparatorChoice != nil {
                return "valueQuantity.comparator"
            }
            if providerExtension != nil {
                return "extension:provider.valueCode"
            }
            return componentDataAbsentReason ? "component.dataAbsentReason" : name
        }

        init(
            name: String,
            kind: Kind,
            repeating: Bool,
            table: Int,
            ruleID: Int,
            identifierSlice: IdentifierSlice? = nil,
            componentDataAbsentReason: Bool = false,
            componentAbsencePartition: ComponentAbsencePartition? = nil,
            componentSlice: ComponentSlice? = nil,
            rootValueChoice: InheritedInvariantEvaluator.Member? = nil,
            identifierAggregate: Bool = false,
            quantityComparatorChoice: InheritedInvariantEvaluator.Member? = nil,
            providerExtension: ProviderExtension? = nil,
            sourceTypeExtensionChoice: InheritedInvariantEvaluator.Member? = nil,
            canonicalRule: String
        ) {
            self.name = name
            self.metadataName = "_" + name
            self.kind = kind
            self.repeating = repeating
            self.table = table
            self.ruleID = ruleID
            self.identifierSlice = identifierSlice
            self.componentDataAbsentReason = componentDataAbsentReason
            self.componentAbsencePartition = componentAbsencePartition
            self.componentSlice = componentSlice
            self.rootValueChoice = rootValueChoice
            self.identifierAggregate = identifierAggregate
            self.quantityComparatorChoice = quantityComparatorChoice
            self.providerExtension = providerExtension
            self.sourceTypeExtensionChoice = sourceTypeExtensionChoice
            self.canonicalRule = canonicalRule
        }

        // nil distinguishes unproved wire representation from an occurrence collection.
        // swiftlint:disable:next discouraged_optional_collection
        fileprivate func occurrences(in root: Object, remaining: inout Int) -> [LosslessJSONValue]? {
            guard root[metadataName] == nil, let value = root[name] else {
                return nil
            }
            let values: [LosslessJSONValue]
            if repeating {
                guard let array = value.array, !array.isEmpty else {
                    return nil
                }
                values = array
            } else {
                guard value.array == nil else {
                    return nil
                }
                values = [value]
            }
            guard values.count <= remaining else {
                return nil
            }
            remaining -= values.count
            return values
        }

        fileprivate func fingerprint(canonicalProfile: String) -> String {
            // The same canonical profile/rule pair as the general structural coverage view.
            let canonical = "{\"profile\":\(canonicalProfile),\"rule\":\(canonicalRule)}"
            return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        }
    }

    struct Profile: Sendable {
        let resourceType: String
        let fields: [Int]
        let unmapped: [Int]
    }

    static func evaluate(_ value: LosslessJSONValue, index: Int, kind: Kind, table: Table, remaining: inout Int) -> Occurrence {
        switch kind {
        case .code:
            return .init(index: index, membership: table.primitive(value), matchingCodingIndices: [], unresolvedCodingIndices: [])
        case .coding:
            return .init(index: index, membership: table.coding(value), matchingCodingIndices: [], unresolvedCodingIndices: [])
        case .concept:
            return concept(value, index: index, table: table, remaining: &remaining)
        }
    }

    private static func concept(_ value: LosslessJSONValue, index: Int, table: Table, remaining: inout Int) -> Occurrence {
        let unresolved = Occurrence(index: index, membership: .unresolved, matchingCodingIndices: [], unresolvedCodingIndices: [])
        guard let object = value.object, Set(object.keys).isSubset(of: ["id", "coding", "text"]),
              object["id"] == nil || object["id"]?.string?.isEmpty == false,
              object["text"] == nil || object["text"]?.string?.isEmpty == false else {
            return unresolved
        }
        guard let rawCodings = object["coding"] else {
            // Text alone cannot satisfy a required CodeableConcept binding. Empty or extension-only content defers.
            return object["text"] == nil ? unresolved
                : .init(index: index, membership: .nonmember, matchingCodingIndices: [], unresolvedCodingIndices: [])
        }
        guard let codings = rawCodings.array, !codings.isEmpty, codings.count <= remaining else {
            return unresolved
        }
        remaining -= codings.count
        var matches: [Int] = []
        var unknown: [Int] = []
        for (position, coding) in codings.enumerated() {
            switch table.coding(coding) {
            case .member: matches.append(position)
            case .unresolved: unknown.append(position)
            case .nonmember: break
            }
        }
        let membership: Membership = !matches.isEmpty ? .member : unknown.isEmpty ? .nonmember : .unresolved
        return .init(index: index, membership: membership, matchingCodingIndices: matches, unresolvedCodingIndices: unknown)
    }
}

extension RequiredBindingEvaluator {
    struct ComponentSlice: Sendable {
        let name: String
        let system: String
        let code: String
        let valueChoice: InheritedInvariantEvaluator.Member

        /// Shared selection proof for binding and inherited component occurrences.
        static func selection(_ component: Object, system: String, code: String) -> Membership {
            guard component["resourceType"] == nil, component["modifierExtension"] == nil, component["_code"] == nil else {
                return .unresolved
            }
            return RequiredBindingEvaluator.literalConceptSelection(component["code"], system: system, code: code)
        }

        func selection(_ component: Object) -> Membership {
            Self.selection(component, system: system, code: code)
        }
    }

    struct IdentifierSlice: Sendable {
        let name: String
        let system: String
        let code: String

        // Only a single literal Coding can prove one of the distinct generated patterns.
        // A concept containing translations or two role codes may satisfy multiple slices.
        func selection(_ identifier: Object) -> Membership {
            guard IdentifierUseCollection.literalIdentifier(identifier) else {
                return .unresolved
            }
            return RequiredBindingEvaluator.literalConceptSelection(identifier["type"], system: system, code: code)
        }
    }
    // Exact single Coding pattern used by both Identifier and component selectors.
    static func literalConceptSelection(_ value: LosslessJSONValue?, system: String, code: String) -> Membership {
        guard let concept = value?.object,
              Set(concept.keys).isSubset(of: ["id", "coding", "text"]),
              concept["id"] == nil || concept["id"]?.string?.isEmpty == false,
              concept["text"] == nil || concept["text"]?.string?.isEmpty == false,
              let codings = concept["coding"]?.array, codings.count == 1,
              let coding = codings[0].object else {
            return .unresolved
        }
        return literalCodingSelection(coding, system: system, code: code)
    }

    static func literalCodingSelection(_ coding: [String: LosslessJSONValue], system: String, code: String) -> Membership {
        guard Table.literalCoding(coding),
              let writtenSystem = coding["system"]?.string, !writtenSystem.isEmpty, writtenSystem.utf8.count <= 1024,
              InheritedInvariantEvaluator.literalAbsoluteURL(writtenSystem) || writtenSystem.utf8.elementsEqual("urn:iso:std:iso:11073:10101".utf8),
              let writtenCode = coding["code"]?.string, Table.validCode(writtenCode) else {
            return .unresolved
        }
        return writtenSystem.utf8.elementsEqual(system.utf8) && writtenCode.utf8.elementsEqual(code.utf8) ? .member : .nonmember
    }
}

extension RequiredBindingEvaluator.Field {
    private static func selectedConcept(
        in root: RequiredBindingEvaluator.Object, choice: InheritedInvariantEvaluator.Member, remaining: inout Int
    ) -> LosslessJSONValue? {
        guard case .known(let occurrences) = choice.read(root, remaining: &remaining),
              occurrences.count == 1, let occurrence = occurrences.first, occurrence.representation == .object else {
            return nil
        }
        return .object(occurrence.members)
    }

    fileprivate func evidence(
        in root: RequiredBindingEvaluator.Object,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        identifiers: inout RequiredBindingEvaluator.IdentifierUseCollection?
    ) -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        if identifierAggregate || identifierSlice != nil {
            if identifiers == nil {
                identifiers = RequiredBindingEvaluator.IdentifierUseCollection(in: root, table: table, tableIndex: self.table, remaining: &remaining)
            }
            guard let identifiers, identifiers.tableIndex == self.table else {
                return ([], true)
            }
            return identifiers.evidence(slice: identifierSlice)
        }
        if let componentAbsencePartition {
            return componentAbsencePartition.evidence(in: root, table: table, remaining: &remaining)
        }
        if componentDataAbsentReason || componentSlice != nil {
            return componentEvidence(in: root, table: table, remaining: &remaining)
        }
        if let rootValueChoice {
            return choiceEvidence(in: root, choice: rootValueChoice, table: table, remaining: &remaining)
        }
        if let quantityComparatorChoice {
            return RequiredBindingEvaluator.quantityComparatorEvidence(
                in: root, choice: quantityComparatorChoice, table: table, remaining: &remaining
            )
        }
        if let providerExtension {
            return providerExtension.evidence(in: root, table: table, remaining: &remaining)
        }
        guard let values = occurrences(in: root, remaining: &remaining) else {
            return ([], true)
        }
        let results = values.enumerated().map { position, value in
            RequiredBindingEvaluator.evaluate(value, index: position, kind: kind, table: table, remaining: &remaining)
        }
        return (results, false)
    }

    fileprivate func choiceEvidence(
        in root: RequiredBindingEvaluator.Object,
        choice: InheritedInvariantEvaluator.Member,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int
    ) -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        guard let concept = Self.selectedConcept(in: root, choice: choice, remaining: &remaining) else {
            return ([], true)
        }
        return ([RequiredBindingEvaluator.evaluate(concept, index: 0, kind: kind, table: table, remaining: &remaining)], false)
    }

    fileprivate func componentEvidence(
        in root: RequiredBindingEvaluator.Object, table: RequiredBindingEvaluator.Table, remaining: inout Int
    ) -> (values: [RequiredBindingEvaluator.Occurrence], unresolved: Bool) {
        let member = StructuralRuleEvaluator.Member(name: "component", repeating: true, wireKind: .object)
        guard case .known(let components) = member.occurrences(in: root, remaining: &remaining) else {
            return ([], true)
        }
        var results: [RequiredBindingEvaluator.Occurrence] = []
        var unresolved = false
        for (index, value) in components.enumerated() {
            guard member.wireKind.matches(value), let component = value.object, component["modifierExtension"] == nil else {
                unresolved = true
                continue
            }
            let concept: LosslessJSONValue
            if let componentSlice {
                switch componentSlice.selection(component) {
                case .unresolved:
                    unresolved = true
                    continue
                case .nonmember:
                    continue
                case .member:
                    break
                }
                guard let chosen = Self.selectedConcept(in: component, choice: componentSlice.valueChoice, remaining: &remaining) else {
                    unresolved = true
                    continue
                }
                concept = chosen
            } else {
                guard let occurrences = occurrences(in: component, remaining: &remaining), let value = occurrences.first else {
                    unresolved = true
                    continue
                }
                concept = value
            }
            results.append(RequiredBindingEvaluator.evaluate(concept, index: index, kind: kind, table: table, remaining: &remaining))
        }
        return (results, unresolved || results.isEmpty)
    }
}

extension RequiredBindingEvaluator {
    /// No terminology tables or evidence traversal are used by the ordinary validator unless called explicitly.
    package static func evaluate(_ written: LosslessJSONValue, profileIdentity: [String]) -> RequiredBindingProfileEvidence? {
        // All generated profile identities are ASCII. Do not admit a canonically equivalent Unicode alias.
        guard profileIdentity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let profileIndex = GeneratedProfileValidation.requiredBindingProfiles[profileIdentity],
              let root = written.object, root["modifierExtension"] == nil, root["implicitRules"] == nil else {
            return nil
        }
        let profile = GeneratedProfileValidation.requiredBindingProfileShapes[profileIndex]
        guard root["resourceType"]?.string?.utf8.elementsEqual(profile.resourceType.utf8) == true else {
            return nil
        }
        let canonicalProfile = String(decoding: LosslessJSONValue.array(profileIdentity.map { .string($0) }).canonicalBytes(), as: UTF8.self)
        var findings: [RequiredBindingProfileEvidence.Finding] = []
        var unresolved = profile.unmapped
        var notApplicable: [Int] = []
        var identifiers: IdentifierUseCollection?
        var remaining = 4096
        for index in profile.fields {
            let field = GeneratedProfileValidation.requiredBindingFields[index]
            let table = GeneratedProfileValidation.requiredBindingTables[field.table]
            let selected = field.evidence(in: root, table: table, remaining: &remaining, identifiers: &identifiers)
            guard !selected.values.isEmpty else {
                if selected.unresolved {
                    unresolved.append(field.ruleID)
                } else {
                    notApplicable.append(field.ruleID)
                }
                continue
            }
            if selected.unresolved || selected.values.contains(where: { $0.membership == .unresolved }) {
                unresolved.append(field.ruleID)
            }
            findings.append(.init(
                ruleID: field.ruleID,
                fingerprint: field.fingerprint(canonicalProfile: canonicalProfile),
                field: field.diagnosticPath,
                tableIndex: field.table,
                occurrences: selected.values
            ))
        }
        let applicability = componentApplicability(root, identity: profileIdentity, canonicalProfile: canonicalProfile, remaining: &remaining)
        let absent = applicability.filter { $0.occurrences.isEmpty && !$0.unresolved }.map(\.ruleID)
        return .init(
            identity: profileIdentity,
            inventorySHA256: GeneratedProfileValidation.coverageSHA256,
            findings: findings,
            unresolvedRuleIDs: unresolved.filter { !absent.contains($0) }.sorted(),
            notApplicableRuleIDs: (notApplicable + absent).sorted(),
            choiceApplicability: applicability
        )
    }
}
