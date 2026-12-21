//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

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
        /// Physical array index, including the original Identifier index for sliced use.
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
}

/// Bounded, opt-in membership checks against already parsed original FHIR JSON.
/// The caller selects an applicable profile. Other constraints and unsupported binding occurrences remain unresolved.
package enum RequiredBindingEvaluator {
    typealias Membership = RequiredBindingProfileEvidence.Membership
    private typealias Occurrence = RequiredBindingProfileEvidence.Occurrence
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

        private static func validCode(_ code: String) -> Bool {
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

        fileprivate func isCaseAlias(_ code: String) -> Bool {
            let written = Data(code.utf8)
            return !codes.contains(written) && codes.contains(Data(code.lowercased().utf8))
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
        let member: StructuralRuleEvaluator.Member
        let kind: Kind
        let table: Int
        let ruleID: Int
        let identifierSlice: IdentifierSlice?
        let canonicalRule: String

        init(
            name: String,
            kind: Kind,
            repeating: Bool,
            table: Int,
            ruleID: Int,
            identifierSlice: IdentifierSlice? = nil,
            canonicalRule: String
        ) {
            self.member = .init(name: name, repeating: repeating, wireKind: kind == .code ? .string : .object)
            self.kind = kind
            self.table = table
            self.ruleID = ruleID
            self.identifierSlice = identifierSlice
            self.canonicalRule = canonicalRule
        }
    }

    struct Profile: Sendable {
        let resourceType: String
        let fields: [Int]
        let unmapped: [Int]
    }

    /// No terminology tables or evidence traversal are used by the ordinary validator unless called explicitly.
    package static func evaluate(_ written: LosslessJSONValue, profileIdentity: [String]) -> RequiredBindingProfileEvidence? {
        // All generated profile identities are ASCII. Do not admit a canonically equivalent Unicode alias.
        guard profileIdentity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let profileIndex = GeneratedProfileValidation.requiredBindingProfiles[profileIdentity],
              let canonicalProfile = GeneratedProfileValidation.structuralProfiles[profileIdentity]?.canonicalIdentity,
              let root = written.object, root["modifierExtension"] == nil, root["_modifierExtension"] == nil,
              root["implicitRules"] == nil, root["_implicitRules"] == nil else {
            return nil
        }
        let profile = GeneratedProfileValidation.requiredBindingProfileShapes[profileIndex]
        guard root["resourceType"]?.string?.utf8.elementsEqual(profile.resourceType.utf8) == true else {
            return nil
        }
        var findings: [RequiredBindingProfileEvidence.Finding] = []
        var unresolved = profile.unmapped
        var remaining = StructuralRuleEvaluator.occurrenceBudget
        for index in profile.fields {
            let field = GeneratedProfileValidation.requiredBindingFields[index]
            let table = GeneratedProfileValidation.requiredBindingTables[field.table]
            let occurrences = evaluate(field, in: root, table: table, remaining: &remaining)
            guard !occurrences.isEmpty else {
                unresolved.append(field.ruleID)
                continue
            }
            if occurrences.contains(where: { $0.membership == .unresolved }) {
                unresolved.append(field.ruleID)
            }
            let rule = ProfileRuleIdentity.bound(id: field.ruleID, canonicalRule: field.canonicalRule, canonicalProfile: canonicalProfile)
            findings.append(.init(
                ruleID: rule.id,
                fingerprint: rule.fingerprint,
                field: field.identifierSlice.map { "identifier:\($0.name).use" } ?? field.member.name,
                tableIndex: field.table,
                occurrences: occurrences
            ))
        }
        return .init(
            identity: profileIdentity,
            inventorySHA256: GeneratedProfileValidation.coverageSHA256,
            findings: findings,
            unresolvedRuleIDs: unresolved.sorted()
        )
    }

    private static func evaluate(_ field: Field, in root: Object, table: Table, remaining: inout Int) -> [Occurrence] {
        if let selector = field.identifierSlice {
            guard case .known(let values) = IdentifierSlice.member.occurrences(in: root, remaining: &remaining),
                  case .known(let selected) = selector.select(
                      Array(values.enumerated()),
                      remaining: &remaining,
                      members: { $0.element.object }
                  ) else {
                return []
            }
            var results: [Occurrence] = []
            for (index, value) in selected {
                let identifier = value.object
                guard identifier?["_use"] == nil else {
                    return []
                }
                guard let use = identifier?["use"] else {
                    continue
                }
                guard let code = use.string, LiteralConcept.literalCode(code), !table.isCaseAlias(code) else {
                    return []
                }
                results.append(evaluate(use, index: index, kind: field.kind, table: table, remaining: &remaining))
            }
            return results
        }
        guard case .known(let values) = field.member.occurrences(in: root, remaining: &remaining) else {
            return []
        }
        return values.enumerated().map { index, value in
            evaluate(value, index: index, kind: field.kind, table: table, remaining: &remaining)
        }
    }

    private static func evaluate(_ value: LosslessJSONValue, index: Int, kind: Kind, table: Table, remaining: inout Int) -> Occurrence {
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
    struct LiteralConcept: Sendable {
        let system: String
        let code: String

        static func read(_ value: LosslessJSONValue?, allowsMDC: Bool = false) -> Self? {
            guard let concept = value?.object,
                  Set(concept.keys).isSubset(of: ["id", "coding", "text"]),
                  concept["id"] == nil || concept["id"]?.string?.isEmpty == false,
                  concept["text"] == nil || concept["text"]?.string?.isEmpty == false,
                  let codings = concept["coding"]?.array, codings.count == 1,
                  let coding = codings[0].object, Table.literalCoding(coding),
                  let writtenSystem = coding["system"]?.string,
                  InheritedInvariantEvaluator.literalAbsoluteURL(writtenSystem)
                      || (allowsMDC && writtenSystem.utf8.elementsEqual("urn:iso:std:iso:11073:10101".utf8)),
                  let writtenCode = coding["code"]?.string, literalCode(writtenCode) else {
                return nil
            }
            return .init(system: writtenSystem, code: writtenCode)
        }

        fileprivate static func literalCode(_ code: String) -> Bool {
            !code.isEmpty && code.utf8.count <= 256 && code.utf8.allSatisfy { (33...126).contains($0) }
        }

        func matches(system expectedSystem: String, code expectedCode: String) -> Bool {
            system.utf8.elementsEqual(expectedSystem.utf8) && code.utf8.elementsEqual(expectedCode.utf8)
        }

        func differsOnlyInCase(system expectedSystem: String, code expectedCode: String) -> Bool {
            system.lowercased() == expectedSystem.lowercased() && code.lowercased() == expectedCode.lowercased()
        }
    }

    struct IdentifierSlice: Sendable {
        enum Selection<Value> {
            case known([Value])
            case unresolved
        }

        struct Pattern: Sendable {
            let name: String
            let system: String
            let code: String
        }

        static let member = StructuralRuleEvaluator.Member(name: "identifier", repeating: true, wireKind: .object)

        let name: String
        let closed: Bool
        let patterns: [Pattern]

        private static func supportedMember(_ key: String, _ value: LosslessJSONValue) -> Bool {
            switch key {
            case "id":
                value.string.map(RepositoryID.isValidFHIRID) == true
            case "use", "system", "value":
                value.string?.isEmpty == false
            case "type":
                value.object != nil
            case "_use", "period":
                // The current selector proves id-only nested Elements. Richer
                // Period, Reference, and extension content needs its own proof.
                value.object.map { $0.count == 1 && $0["id"]?.string.map(RepositoryID.isValidFHIRID) == true } == true
            default:
                false
            }
        }

        // The generated proof accepts only distinct single-Coding patterns. Read every
        // physical discriminator before returning a selection to either caller.
        func select<Value>(_ values: [Value], remaining: inout Int, members: (Value) -> Object?) -> Selection<Value> {
            var selected: [Value] = []
            for value in values {
                guard let identifier = members(value),
                      StructuralRuleEvaluator.modifierContextIsKnown(.object(identifier), remaining: &remaining) else {
                    return .unresolved
                }
                switch membership(identifier) {
                case .member: selected.append(value)
                case .nonmember: break
                case .unresolved: return .unresolved
                }
            }
            return .known(selected)
        }

        private func membership(_ identifier: Object) -> Membership {
            if !closed, InheritedInvariantEvaluator.isLiteralUntypedIdentifier(identifier) {
                // A literal system/value Identifier cannot match a type pattern in open slicing.
                return .nonmember
            }
            guard identifier.allSatisfy(Self.supportedMember),
                  let coding = LiteralConcept.read(identifier["type"]) else {
                return .unresolved
            }
            for pattern in patterns {
                if coding.matches(system: pattern.system, code: pattern.code) {
                    return pattern.name == name ? .member : .nonmember
                }
                if coding.differsOnlyInCase(system: pattern.system, code: pattern.code) {
                    return .unresolved
                }
            }
            return closed ? .unresolved : .nonmember
        }
    }
}
