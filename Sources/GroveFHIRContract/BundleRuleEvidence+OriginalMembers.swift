//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension BundleRuleEvidence {
    package struct ReferenceObligation: Equatable, Sendable {
        package struct Reference: Equatable, Sendable {
            package let id: Int
            package let canonical: String
            package let fingerprint: String
            package let resolution: String
        }

        package let element: String
        package let typeRule: ProfileRuleIdentity
        package let references: [Reference]
        /// The scoped target proof does not establish the full target profile closure.
        package var complete: Bool { false }
    }

    package struct EntryKeyStructure: Equatable, Sendable {
        package let entryIndex: Int
        package let extensionIndex: Int
        package let structure: StructuralProfileEvidence
        package let inapplicableReferences: [ReferenceObligation.Reference]
        package let verifiedReferences: [ReferenceObligation.Reference]
    }

    struct EntryKeyClosure: Sendable {
        let rule: ProfileRuleIdentity
        let keyRuleIDs: Set<Int>
        let keyReferenceIDs: Set<Int>
        let accountedMetadataIDs: Set<Int>
        let references: [ReferenceObligation.Reference]
        let backbone: ReferenceObligation.Reference
        let bundleBase: ReferenceObligation.Reference

        func covers(_ entry: EntryKeyStructure) -> Bool {
            let structure = entry.structure
            let accountedReferences = entry.inapplicableReferences.map(\.id) + entry.verifiedReferences.map(\.id)
            let accountedRules = structure.findings.map(\.rule.id) + structure.invariantFindings.map(\.rule.id)
                + structure.notApplicableRuleIDs + structure.unresolvedRuleIDs
            return Set(accountedRules) == keyRuleIDs
                && Set(accountedReferences) == keyReferenceIDs && accountedReferences.count == keyReferenceIDs.count
                && structure.findings.allSatisfy(\.passed) && structure.invariantFindings.allSatisfy(\.passed)
                && structure.unresolvedRuleIDs.allSatisfy(accountedMetadataIDs.contains)
        }
    }

    enum OriginalMemberScope: Equatable, Sendable {
        case root
        case identifier
        case entry
        case agent
        case entity
        case entityWhat
        case entityIdentifier
        case observationReferenceRange

        private func missing(_ member: String, in object: [String: LosslessJSONValue]) -> Bool {
            object[member] == nil && object["_" + member] == nil
        }

        func isAbsent(_ member: String, in root: [String: LosslessJSONValue]) -> Bool {
            switch self {
            case .root, .observationReferenceRange:
                return missing(member, in: root) && (self == .root || componentRangesAreAbsent(in: root))
            case .identifier:
                return identifierMemberIsAbsent(member, in: root)
            case .agent:
                guard root["_agent"] == nil, let agents = root["agent"]?.array, !agents.isEmpty else {
                    return false
                }
                // An assembler can be any written agent until its discriminator has been proved.
                return agents.allSatisfy { agent in
                    guard let object = agent.object, object["_who"] == nil,
                          let who = object["who"]?.object, !who.isEmpty else {
                        return false
                    }
                    return missing(member, in: object)
                }
            case .entity, .entityWhat, .entityIdentifier:
                return entityMemberIsAbsent(member, in: root)
            case .entry:
                guard root["_entry"] == nil, let entries = root["entry"]?.array, !entries.isEmpty else {
                    return false
                }
                return entries.allSatisfy { entry in
                    guard let object = entry.object else {
                        return false
                    }
                    return missing(member, in: object)
                }
            }
        }

        // Observation.component.referenceRange reuses the root definition by contentReference.
        private func componentRangesAreAbsent(in root: [String: LosslessJSONValue]) -> Bool {
            guard root["_component"] == nil else {
                return false
            }
            guard let written = root["component"] else {
                return true
            }
            guard let components = written.array, !components.isEmpty else {
                return false
            }
            return components.allSatisfy { component in
                guard let object = component.object, !object.isEmpty else {
                    return false
                }
                return missing("referenceRange", in: object)
            }
        }

        private func identifierMemberIsAbsent(_ member: String, in root: [String: LosslessJSONValue]) -> Bool {
            if missing("identifier", in: root) {
                return true
            }
            guard root["_identifier"] == nil, let identifier = root["identifier"]?.object else {
                return false
            }
            return missing(member, in: identifier)
        }

        private func entityMemberIsAbsent(_ member: String, in root: [String: LosslessJSONValue]) -> Bool {
            guard root["_entity"] == nil, let entities = root["entity"]?.array, entities.count == 1,
                  let entity = entities.first?.object, entity["_what"] == nil,
                  let what = entity["what"]?.object, missing("reference", in: what),
                  what["_identifier"] == nil, let identifier = what["identifier"]?.object,
                  identifier["value"]?.string?.isEmpty == false else {
                return false
            }
            return switch self {
            case .entity: missing(member, in: entity)
            case .entityWhat: missing(member, in: what)
            case .entityIdentifier: missing(member, in: identifier)
            default: false
            }
        }
    }

    struct ReferenceAbsenceGroup: Sendable {
        let scope: OriginalMemberScope
        let member: String
        let references: [ReferenceObligation.Reference]

        func isAbsent(in root: [String: LosslessJSONValue]) -> Bool {
            scope.isAbsent(member, in: root)
        }
    }

    struct RuleAbsenceGroup: Sendable {
        let scope: OriginalMemberScope
        let member: String
        let rules: [ProfileRuleIdentity]

        func isAbsent(in root: [String: LosslessJSONValue]) -> Bool {
            scope.isAbsent(member, in: root)
        }
    }

    struct PrimitiveReferenceCheck: Sendable {
        enum Scope: Sendable {
            case root
            case entryFullURL
        }

        let scope: Scope
        let member: String
        let ruleID: Int
        let reference: ReferenceObligation.Reference

        func established(
            in root: [String: LosslessJSONValue],
            findings: [Finding],
            checkedEntryURLs: [String?] = []
        ) -> Bool {
            guard findings.contains(where: { $0.rule.id == ruleID && $0.status == .verified }) else {
                return false
            }
            // Extensions on the primitive create separate datatype obligations.
            switch scope {
            case .root:
                return root["_" + member] == nil && root[member]?.string != nil
            case .entryFullURL:
                guard root["_entry"] == nil, let written = root["entry"]?.array, !written.isEmpty,
                      written.count == checkedEntryURLs.count else {
                    return false
                }
                // Graph validation established the decoded deterministic UUID URNs.
                // Require byte equality to establish the same claim for the original string.
                return zip(written, checkedEntryURLs).allSatisfy { entry, expected in
                    guard let object = entry.object, object["_" + member] == nil,
                          let raw = object[member]?.string, let expected else {
                        return false
                    }
                    return raw.utf8.elementsEqual(expected.utf8)
                }
            }
        }
    }

    static func bundleRuleAbsences(in root: [String: LosslessJSONValue], entryIndices: [Int]) -> [Finding] {
        guard StructuralRuleEvaluator.modifierContextIsKnown(.object(root)) else {
            return []
        }
        var findings: [Finding] = []
        for group in GeneratedProfileValidation.exchangeRuleAbsenceGroups where group.isAbsent(in: root) {
            let indices = group.scope == .entry ? entryIndices : []
            findings += group.rules.map { .init(rule: $0, status: .notApplicable, entryIndices: indices) }
        }
        return findings
    }

    static func exactEntryFindings(
        entryIndices: [Int],
        exactKeyInEveryEntry: Bool,
        onlyKeyExtensionInEveryEntry: Bool,
        noLinks: Bool,
        hasTypeExtension: Bool
    ) -> [Finding] {
        // R4 collection Bundles impose no entry order. An extended type token defers.
        let statuses: [(Int, Finding.Status)] = [
            (16841, hasTypeExtension ? .unresolved : .notApplicable),
            (16850, .verified), (16851, exactKeyInEveryEntry ? .verified : .unresolved),
            (16852, exactKeyInEveryEntry ? .verified : .unresolved),
            (16853, onlyKeyExtensionInEveryEntry ? .verified : .unresolved),
            (16855, exactKeyInEveryEntry ? .verified : .unresolved),
            (16856, exactKeyInEveryEntry ? .verified : .unresolved),
            (16858, exactKeyInEveryEntry ? .verified : .unresolved),
            (16859, exactKeyInEveryEntry ? .verified : .unresolved),
            (16869, noLinks ? .notApplicable : .unresolved),
            (16870, noLinks ? .notApplicable : .unresolved),
            (16872, noLinks ? .verified : .unresolved),
            (16873, noLinks ? .verified : .unresolved),
            (16874, .verified)
        ]
        return statuses.compactMap { id, status in
            guard let fingerprint = GeneratedProfileValidation.exchangeEnvelopeFingerprints[id] else {
                return nil
            }
            return Finding(rule: .init(id: id, fingerprint: fingerprint), status: status, entryIndices: entryIndices)
        }
    }
}
