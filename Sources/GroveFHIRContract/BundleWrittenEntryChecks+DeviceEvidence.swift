//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

extension BundleWrittenEntryChecks {
    struct DeviceIdentifierCopyPlan: Sendable {
        let identity: [String]
        let effectiveRuleCount: Int
        let effectiveReferenceCount: Int
        let rules: [ProfileRuleIdentity]
        let references: [BundleRuleEvidence.ReferenceObligation.Reference]
    }

    static func deviceIdentifierCopies(
        in root: [String: LosslessJSONValue], graph: ExchangeGraph, envelope: String?, indices: [Int]
    ) -> [BundleRuleEvidence.Profile] {
        guard let envelope, !indices.isEmpty, root["_entry"] == nil, root["_resourceType"] == nil,
              hasProfileOnlyMeta(in: root, canonical: envelope),
              let entries = graph.bundle.entry, let written = root["entry"]?.array else {
            return []
        }
        return indices.compactMap { index in
            guard entries.indices.contains(index), written.indices.contains(index), let entry = written[index].object,
                  let url = entries[index].fullUrl?.value?.url.absoluteString, entry["fullUrl"]?.hasExactString(url) == true,
                  case .device(let device)? = entries[index].resource,
                  let profiles = device.meta?.profile, profiles.count == 1,
                  let canonical = profiles.first?.value?.url.absoluteString,
                  let key = occurrence(in: entry, url: entryKeyURL)?.identifier,
                  let identifiers = device.identifier, identifiers.contains(where: { identifier in
                      guard let coding = identifier.type?.coding, coding.contains(where: {
                          $0.system?.value?.url.absoluteString == Canonicals.identifierRoleCodeSystemValue
                              && $0.code?.value?.string == GroveIdentifierRole.deviceSnapshot.rawValue
                      }), let system = identifier.system?.value?.url.absoluteString,
                            let value = identifier.value?.value?.string else {
                          return false
                      }
                      return Data(system.utf8) == key.system && Data(value.utf8) == key.value
                  }) else {
                return nil
            }
            return deviceIdentifierCopy(in: entry, at: index, canonical: canonical)
        }
    }

    /// Attributes the bindings of the unique original snapshot Identifier to its exact Device claim.
    static func deviceIdentifierCopy(
        in entry: [String: LosslessJSONValue], at index: Int, canonical: String
    ) -> BundleRuleEvidence.Profile? {
        guard let plan = GeneratedProfileValidation.deviceIdentifierCopies[canonical],
              entry.count == 3, entry["fullUrl"]?.string != nil,
              let extensions = entry["extension"]?.array, extensions.count == 1,
              let key = extensions.first?.object, key.count == 2,
              key["url"]?.hasExactString(entryKeyURL) == true,
              let resource = entry["resource"]?.object, resource["resourceType"]?.hasExactString("Device") == true,
              resource["_resourceType"] == nil, resource["_identifier"] == nil,
              hasProfileOnlyMeta(in: resource, canonical: plan.identity[1]),
              StructuralRuleEvaluator.modifierContextIsKnown(.object(entry)),
              let identifiers = resource["identifier"]?.array,
              canonical != Profile.groveHostDevice.value?.url.absoluteString || identifiers.count == 1 else {
            return nil
        }
        let system = Canonicals.identifierRoleCodeSystemValue
        let code = GroveIdentifierRole.deviceSnapshot.rawValue
        guard let offset = uniqueSnapshotOffset(in: identifiers, system: system, code: code),
              hasExactIdentifierCopy(identifiers[offset], of: key["valueIdentifier"], codingSystem: system, code: code),
              !_Concurrency.Task<Never, Never>.isCancelled else {
            return nil
        }
        return .init(
            identity: plan.identity,
            effectiveRuleCount: plan.effectiveRuleCount,
            effectiveReferenceCount: plan.effectiveReferenceCount,
            findings: plan.rules.map {
                .init(rule: $0, status: .verified, entryIndices: [index], resourceLocation: "identifier[\(offset)].type")
            },
            verifiedReferences: plan.references
        )
    }

    /// An unrecognized role spelling in any sibling leaves the snapshot occurrence unproved.
    private static func uniqueSnapshotOffset(in identifiers: [LosslessJSONValue], system: String, code: String) -> Int? {
        var snapshot: Int?
        for (offset, identifier) in identifiers.enumerated() {
            guard let identifier = identifier.object, identifier["_type"] == nil else {
                return nil
            }
            guard let writtenType = identifier["type"] else {
                continue
            }
            guard let type = writtenType.object, !type.isEmpty, type["_coding"] == nil else {
                return nil
            }
            guard let writtenCodings = type["coding"] else {
                continue
            }
            guard let codings = writtenCodings.array, !codings.isEmpty else {
                return nil
            }
            for value in codings {
                let membership = snapshotCodingMembership(value, system: system, code: code)
                if membership == .nonmember {
                    continue
                }
                guard membership == .member, snapshot == nil else {
                    return nil
                }
                snapshot = offset
            }
        }
        return snapshot
    }

    private static func snapshotCodingMembership(
        _ value: LosslessJSONValue, system: String, code: String
    ) -> RequiredBindingEvaluator.Membership {
        guard let coding = value.object, coding["_system"] == nil, coding["_code"] == nil,
              let writtenSystem = coding["system"], let writtenCode = coding["code"] else {
            return .unresolved
        }
        // Only the two discriminator fields determine whether this sibling can carry the role.
        return RequiredBindingEvaluator.literalCodingSelection(
            ["system": writtenSystem, "code": writtenCode], system: system, code: code
        )
    }
}
