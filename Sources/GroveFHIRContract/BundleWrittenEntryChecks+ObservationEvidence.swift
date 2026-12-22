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
    struct SourceOutputCopyPlan: Sendable {
        let identity: [String]
        let effectiveRuleCount: Int
        let effectiveReferenceCount: Int
        let rules: [ProfileRuleIdentity]
        let references: [BundleRuleEvidence.ReferenceObligation.Reference]
    }

    static func sourceOutputCopies(
        in root: [String: LosslessJSONValue], graph: ExchangeGraph, exactEnvelope: Bool
    ) -> [BundleRuleEvidence.Profile] {
        guard exactEnvelope, root["_entry"] == nil, root["_resourceType"] == nil,
              hasProfileOnlyMeta(in: root, canonical: GeneratedProfileValidation.exchangeEnvelopeIdentity[1]),
              let entries = graph.bundle.entry, let written = root["entry"]?.array, entries.count == written.count else {
            return []
        }
        return entries.indices.flatMap { index -> [BundleRuleEvidence.Profile] in
            guard case .observation(let observation)? = entries[index].resource,
                  let url = entries[index].fullUrl?.value?.url.absoluteString,
                  let entry = written[index].object, entry["fullUrl"]?.hasExactString(url) == true else {
                return []
            }
            return sourceOutputCopy(in: entry, typed: observation, at: index)
        }
    }

    static func sourceOutputCopy(
        in entry: [String: LosslessJSONValue], typed observation: Observation, at index: Int
    ) -> [BundleRuleEvidence.Profile] {
        guard entry.count == 3, entry["fullUrl"]?.string != nil, let extensions = entry["extension"]?.array, extensions.count == 1,
              let key = extensions.first?.object, key.count == 2, key["url"]?.hasExactString(entryKeyURL) == true,
              let resource = entry["resource"]?.object, resource["resourceType"]?.hasExactString("Observation") == true,
              resource["_resourceType"] == nil, resource["_meta"] == nil, resource["_identifier"] == nil,
              resource["meta"]?.object?.count == 1, ScalarObservationProfile.claim(in: resource) != nil,
              StructuralRuleEvaluator.modifierContextIsKnown(.object(entry)),
              let identifiers = resource["identifier"]?.array, let typed = observation.identifier, typed.count == identifiers.count,
              let offset = sourceOutputOffset(identifiers),
              alignsSourceOutput(typed[offset], written: identifiers[offset], key: key["valueIdentifier"]),
              !_Concurrency.Task<Never, Never>.isCancelled else {
            return []
        }

        let claims = claims(in: resource)
        let typedClaims = observation.meta?.profile?.compactMap { $0.value?.url.absoluteString } ?? []
        let plans = claims.compactMap { GeneratedProfileValidation.observationSourceOutputCopies[$0] }
        guard !claims.isEmpty, claims.count == typedClaims.count, claims.count == plans.count,
              zip(claims, typedClaims).allSatisfy({ $0.utf8.elementsEqual($1.utf8) }),
              zip(claims, plans).allSatisfy({ $0.utf8.elementsEqual($1.identity[1].utf8) }) else {
            return []
        }
        return plans.map { plan in
            .init(
                identity: plan.identity,
                effectiveRuleCount: plan.effectiveRuleCount,
                effectiveReferenceCount: plan.effectiveReferenceCount,
                findings: plan.rules.map {
                    .init(rule: $0, status: .verified, entryIndices: [index], resourceLocation: "identifier[\(offset)].type")
                },
                verifiedReferences: plan.references
            )
        }
    }

    private static func sourceOutputOffset(_ identifiers: [LosslessJSONValue]) -> Int? {
        var selected: Int?
        for (offset, value) in identifiers.enumerated() {
            guard let identifier = value.object, identifier["_type"] == nil else {
                return nil
            }
            guard let type = identifier["type"] else {
                continue
            }
            guard let role = RequiredBindingEvaluator.literalConceptDiscriminator(type) else {
                return nil
            }
            if role.system.utf8.elementsEqual(Canonicals.identifierRoleCodeSystemValue.utf8),
               role.code.utf8.elementsEqual(GroveIdentifierRole.sourceOutput.rawValue.utf8) {
                guard selected == nil else {
                    return nil
                }
                selected = offset
            }
        }
        return selected
    }

    private static func alignsSourceOutput(_ typed: Identifier, written: LosslessJSONValue, key: LosslessJSONValue?) -> Bool {
        let system = Canonicals.identifierRoleCodeSystemValue
        let role = GroveIdentifierRole.sourceOutput.rawValue
        guard hasExactIdentifierCopy(written, of: key, codingSystem: system, code: role),
              let members = written.object, let codings = typed.type?.coding, codings.count == 1, let coding = codings.first,
              let typedSystem = typed.system?.value?.url.absoluteString, let typedValue = typed.value?.value?.string else {
            return false
        }
        return members["system"]?.hasExactString(typedSystem) == true && members["value"]?.hasExactString(typedValue) == true
            && coding.system?.value?.url.absoluteString.utf8.elementsEqual(system.utf8) == true
            && coding.code?.value?.string.utf8.elementsEqual(role.utf8) == true
    }
}
