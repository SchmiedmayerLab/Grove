//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension BundleRuleEvidence {
    enum OriginalMemberScope: Equatable, Sendable {
        case root
        case identifier
        case entry

        func isAbsent(_ member: String, in root: [String: LosslessJSONValue]) -> Bool {
            func missing(_ member: String, in object: [String: LosslessJSONValue]) -> Bool {
                object[member] == nil && object["_" + member] == nil
            }

            switch self {
            case .root:
                return missing(member, in: root)
            case .identifier:
                if missing("identifier", in: root) {
                    return true
                }
                guard root["_identifier"] == nil, let identifier = root["identifier"]?.object else {
                    return false
                }
                return missing(member, in: identifier)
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
}
