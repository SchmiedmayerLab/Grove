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
    struct HostDeviceIdentifierCopyPlan: Sendable {
        let identity: [String]
        let effectiveRuleCount: Int
        let effectiveReferenceCount: Int
        let rules: [ProfileRuleIdentity]
        let references: [BundleRuleEvidence.ReferenceObligation.Reference]
    }

    static func hostDeviceIdentifierCopies(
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
                  case .device(let device)? = entries[index].resource, device.meta?.profile == [Profile.groveHostDevice],
                  let identifiers = device.identifier, identifiers.count == 1, let identifier = identifiers.first,
                  let system = identifier.system?.value?.url.absoluteString, let value = identifier.value?.value?.string,
                  let key = occurrence(in: entry, url: entryKeyURL)?.identifier,
                  Data(system.utf8) == key.system, Data(value.utf8) == key.value else {
                return nil
            }
            return hostDeviceIdentifierCopy(in: entry, at: index)
        }
    }

    /// Attributes only the two bindings of the original host Device snapshot Identifier.
    static func hostDeviceIdentifierCopy(
        in entry: [String: LosslessJSONValue], at index: Int
    ) -> BundleRuleEvidence.Profile? {
        guard let plan = GeneratedProfileValidation.hostDeviceIdentifierCopy,
              let canonical = Profile.groveHostDevice.value?.url.absoluteString, plan.identity[1] == canonical,
              entry.count == 3, entry["fullUrl"]?.string != nil,
              let extensions = entry["extension"]?.array, extensions.count == 1,
              let key = extensions.first?.object, key.count == 2,
              key["url"]?.hasExactString(entryKeyURL) == true,
              let resource = entry["resource"]?.object, resource["resourceType"]?.hasExactString("Device") == true,
              resource["_resourceType"] == nil, resource["_identifier"] == nil,
              hasProfileOnlyMeta(in: resource, canonical: canonical),
              StructuralRuleEvaluator.modifierContextIsKnown(.object(entry)),
              let identifiers = resource["identifier"]?.array, identifiers.count == 1,
              hasExactIdentifierCopy(
                  identifiers.first,
                  of: key["valueIdentifier"],
                  codingSystem: Canonicals.identifierRoleCodeSystemValue,
                  code: GroveIdentifierRole.deviceSnapshot.rawValue
              ), !_Concurrency.Task<Never, Never>.isCancelled else {
            return nil
        }
        return .init(
            identity: plan.identity,
            effectiveRuleCount: plan.effectiveRuleCount,
            effectiveReferenceCount: plan.effectiveReferenceCount,
            findings: plan.rules.map {
                .init(rule: $0, status: .verified, entryIndices: [index], resourceLocation: "identifier[0].type")
            },
            verifiedReferences: plan.references
        )
    }
}
