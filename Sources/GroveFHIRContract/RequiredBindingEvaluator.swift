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
    package var complete: Bool { false }
    package var outcome: ProfileValidationResult.Outcome {
        findings.contains { $0.occurrences.contains { $0.membership == .nonmember } } ? .invalid : .indeterminate
    }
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

        private static func literalCoding(_ object: Object) -> Bool {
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
        let canonicalRule: String

        init(name: String, kind: Kind, repeating: Bool, table: Int, ruleID: Int, canonicalRule: String) {
            self.name = name
            self.metadataName = "_" + name
            self.kind = kind
            self.repeating = repeating
            self.table = table
            self.ruleID = ruleID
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
        let canonicalIdentity = LosslessJSONValue.array(profileIdentity.map { .string($0) }).canonicalBytes()
        let canonicalProfile = String(decoding: canonicalIdentity, as: UTF8.self)
        var findings: [RequiredBindingProfileEvidence.Finding] = []
        var unresolved = profile.unmapped
        var remaining = 4096
        for index in profile.fields {
            let field = GeneratedProfileValidation.requiredBindingFields[index]
            guard let values = field.occurrences(in: root, remaining: &remaining) else {
                unresolved.append(field.ruleID)
                continue
            }
            let table = GeneratedProfileValidation.requiredBindingTables[field.table]
            let occurrences = values.enumerated().map { position, value in
                evaluate(value, index: position, kind: field.kind, table: table, remaining: &remaining)
            }
            if occurrences.contains(where: { $0.membership == .unresolved }) {
                unresolved.append(field.ruleID)
            }
            findings.append(.init(
                ruleID: field.ruleID,
                fingerprint: field.fingerprint(canonicalProfile: canonicalProfile),
                field: field.name,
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
