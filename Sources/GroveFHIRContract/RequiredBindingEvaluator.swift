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
        let documentRelationship: Bool
        let planActionCode: PlanActionCode?
        let nestedPrimitive: NestedPrimitiveBinding?
        let canonicalRule: String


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
            documentRelationship: Bool = false,
            planActionCode: PlanActionCode? = nil,
            nestedPrimitive: NestedPrimitiveBinding? = nil,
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
            self.documentRelationship = documentRelationship
            self.planActionCode = planActionCode
            self.nestedPrimitive = nestedPrimitive
            self.canonicalRule = canonicalRule
        }

        // nil distinguishes unproved wire representation from an occurrence collection.
        // swiftlint:disable:next discouraged_optional_collection
        func occurrences(in root: Object, remaining: inout Int) -> [LosslessJSONValue]? {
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

    private struct DetailedBindings {
        var findings: [RequiredBindingProfileEvidence.Finding] = []
        var unresolved: [Int]
        var notApplicable: [Int] = []

        mutating func record(
            _ field: Field, selected: (values: [Occurrence], unresolved: Bool), canonicalProfile: String
        ) {
            if selected.values.isEmpty {
                if selected.unresolved {
                    unresolved.append(field.ruleID)
                } else {
                    notApplicable.append(field.ruleID)
                }
                return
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
    }

    /// Collects detailed evidence on request using the same predicates as the ordinary validator.
    package static func evaluate(_ written: LosslessJSONValue, profileIdentity: [String]) -> RequiredBindingProfileEvidence? {
        // All generated profile identities are ASCII. Do not admit a canonically equivalent Unicode alias.
        guard profileIdentity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let profileIndex = GeneratedProfileValidation.requiredBindingProfiles[profileIdentity],
              let root = written.object, !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
            return nil
        }
        let profile = GeneratedProfileValidation.requiredBindingProfileShapes[profileIndex]
        guard root["resourceType"]?.string?.utf8.elementsEqual(profile.resourceType.utf8) == true else {
            return nil
        }
        let canonicalIdentity = LosslessJSONValue.array(profileIdentity.map { .string($0) }).canonicalBytes()
        let canonicalProfile = String(decoding: canonicalIdentity, as: UTF8.self)
        var evidence = DetailedBindings(unresolved: profile.unmapped)
        var identifiers: IdentifierUseCollection?
        var remaining = 4096
        let optional = GeneratedProfileValidation.requiredBindingOptionalAbsence[profileIdentity] ?? []
        let needsModifierContext = !optional.isEmpty || profile.fields.contains {
            GeneratedProfileValidation.requiredBindingFields[$0].nestedPrimitive?.requiresValue == false
        }
        let knownModifierContext = needsModifierContext && StructuralRuleEvaluator.modifierContextIsKnown(written)
        for index in profile.fields {
            let field = GeneratedProfileValidation.requiredBindingFields[index]
            let table = GeneratedProfileValidation.requiredBindingTables[field.table]
            let mode = InspectionMode(
                detailed: true, optionalRoot: knownModifierContext && optional.contains(index), optionalLeaf: knownModifierContext
            )
            let selected = field.evidence(in: root, table: table, remaining: &remaining, identifiers: &identifiers, mode: mode)
            evidence.record(field, selected: selected, canonicalProfile: canonicalProfile)
        }
        let applicability = componentApplicability(root, identity: profileIdentity, canonicalProfile: canonicalProfile, remaining: &remaining)
        let absent = applicability.filter { $0.occurrences.isEmpty && !$0.unresolved }.map(\.ruleID)
        return .init(
            identity: profileIdentity,
            inventorySHA256: GeneratedProfileValidation.coverageSHA256,
            findings: evidence.findings,
            unresolvedRuleIDs: evidence.unresolved.filter { !absent.contains($0) }.sorted(),
            notApplicableRuleIDs: (evidence.notApplicable + absent).sorted(),
            choiceApplicability: applicability
        )
    }
}

extension RequiredBindingEvaluator {
    static func collectFailures(
        _ root: Object, fields: [Int], skipping: Set<Int>, remaining: inout Int, into failures: inout [AdmissionFailure]
    ) {
        _ = try? collectFailuresThrowing(root, fields: fields, skipping: skipping, remaining: &remaining, into: &failures)
    }

    static func collectFailuresThrowing(
        _ root: Object,
        fields: [Int],
        skipping: Set<Int>,
        remaining: inout Int,
        into failures: inout [AdmissionFailure],
        checkCancellation: () throws -> Void = { try Task.checkCancellation() }
    ) throws {
        let initialCount = failures.count
        do {
            try checkCancellation()
            guard let resourceType = root["resourceType"]?.string else {
                return
            }
            var identifiers: IdentifierUseCollection?
            for index in fields {
                try checkCancellation()
                let field = GeneratedProfileValidation.requiredBindingFields[index]
                guard !skipping.contains(field.ruleID) else {
                    continue
                }
                let table = GeneratedProfileValidation.requiredBindingTables[field.table]
                if let plan = field.planActionCode {
                    _ = try field.inspectPlanActionCodes(
                        in: root, plan: plan, table: table, remaining: &remaining, checkCancellation: checkCancellation
                    ) { occurrence in
                        if occurrence.membership == .nonmember {
                            failures.append(.init(
                                ruleID: field.ruleID, location: field.planActionFailureLocation(occurrence, plan: plan), kind: .binding
                            ))
                        }
                    }
                } else if field.documentRelationship {
                    _ = field.inspectDocumentRelationships(in: root, table: table, remaining: &remaining) { occurrence in
                        if occurrence.membership == .nonmember {
                            failures.append(.init(
                                ruleID: field.ruleID, location: field.failureLocation(occurrence.index, resourceType: resourceType), kind: .binding
                            ))
                        }
                    }
                } else {
                    _ = field.inspect(
                        in: root, table: table, remaining: &remaining, mode: .init(detailed: false), identifiers: &identifiers
                    ) { occurrence in
                        if occurrence.membership == .nonmember {
                            let location = field.nestedPrimitive?.location(occurrence.index, leaf: field.name, resourceType: resourceType)
                                ?? field.failureLocation(occurrence.index, resourceType: resourceType)
                            failures.append(.init(ruleID: field.ruleID, location: location, kind: .binding))
                        }
                    }
                }
            }
            try checkCancellation()
        } catch {
            failures.removeSubrange(initialCount..<failures.count)
            throw error
        }
    }

    // swiftlint:disable:next function_parameter_count
    static func evaluate(
        _ value: LosslessJSONValue, index: Int, kind: Kind, table: Table, remaining: inout Int, detailed: Bool
    ) -> Occurrence {
        switch kind {
        case .code:
            return .init(index: index, membership: table.primitive(value), matchingCodingIndices: [], unresolvedCodingIndices: [])
        case .coding:
            return .init(index: index, membership: table.coding(value), matchingCodingIndices: [], unresolvedCodingIndices: [])
        case .concept:
            return concept(value, index: index, table: table, remaining: &remaining, detailed: detailed)
        }
    }

    private static func concept(
        _ value: LosslessJSONValue, index: Int, table: Table, remaining: inout Int, detailed: Bool
    ) -> Occurrence {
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
        var foundMember = false
        var foundUnknown = false
        for (position, coding) in codings.enumerated() {
            switch table.coding(coding) {
            case .member:
                foundMember = true
                if detailed { matches.append(position) }
            case .unresolved:
                foundUnknown = true
                if detailed { unknown.append(position) }
            case .nonmember: break
            }
        }
        let membership: Membership = foundMember ? .member : foundUnknown ? .unresolved : .nonmember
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

        static func discriminator(_ identifier: Object) -> LiteralCodingDiscriminator? {
            guard IdentifierUseCollection.literalIdentifier(identifier) else {
                return nil
            }
            return RequiredBindingEvaluator.literalConceptDiscriminator(identifier["type"])
        }

        // Only a single literal Coding can prove one of the distinct generated patterns.
        // A concept containing translations or two role codes may satisfy multiple slices.
        func selection(_ identifier: Object) -> Membership {
            Self.discriminator(identifier)?.membership(system: system, code: code) ?? .unresolved
        }
    }

    struct LiteralCodingDiscriminator {
        let system: String
        let code: String

        func membership(system expectedSystem: String, code expectedCode: String) -> Membership {
            system.utf8.elementsEqual(expectedSystem.utf8) && code.utf8.elementsEqual(expectedCode.utf8) ? .member : .nonmember
        }
    }

    // Exact single Coding pattern used by both Identifier and component selectors.
    static func literalConceptSelection(_ value: LosslessJSONValue?, system: String, code: String) -> Membership {
        literalConceptDiscriminator(value)?.membership(system: system, code: code) ?? .unresolved
    }

    static func literalConceptDiscriminator(_ value: LosslessJSONValue?) -> LiteralCodingDiscriminator? {
        guard let concept = value?.object,
              Set(concept.keys).isSubset(of: ["id", "coding", "text"]),
              concept["id"] == nil || concept["id"]?.string?.isEmpty == false,
              concept["text"] == nil || concept["text"]?.string?.isEmpty == false,
              let codings = concept["coding"]?.array, codings.count == 1,
              let coding = codings[0].object else {
            return nil
        }
        return literalCodingDiscriminator(coding)
    }

    static func literalCodingSelection(_ coding: [String: LosslessJSONValue], system: String, code: String) -> Membership {
        literalCodingDiscriminator(coding)?.membership(system: system, code: code) ?? .unresolved
    }

    private static func literalCodingDiscriminator(_ coding: Object) -> LiteralCodingDiscriminator? {
        guard Table.literalCoding(coding),
              let writtenSystem = coding["system"]?.string, !writtenSystem.isEmpty, writtenSystem.utf8.count <= 1024,
              InheritedInvariantEvaluator.literalAbsoluteURL(writtenSystem) || writtenSystem.utf8.elementsEqual("urn:iso:std:iso:11073:10101".utf8),
              let writtenCode = coding["code"]?.string, Table.validCode(writtenCode) else {
            return nil
        }
        return .init(system: writtenSystem, code: writtenCode)
    }
}
