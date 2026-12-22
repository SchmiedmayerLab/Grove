//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4

extension ConversionProvenanceValidation {
    struct LogicalSource: Sendable {
        typealias Finding = StructuralProfileEvidence.Finding
        typealias Reference = BundleRuleEvidence.ReferenceObligation.Reference

        struct Proof {
            fileprivate let identity: [String]
            fileprivate let plan: LogicalSource

            var references: [Reference] { plan.references }

            func adding(to structure: StructuralProfileEvidence) -> StructuralProfileEvidence {
                StructuralProfileEvidence(
                    identity: structure.identity,
                    inventorySHA256: structure.inventorySHA256,
                    findings: structure.findings + plan.findings,
                    invariantFindings: structure.invariantFindings,
                    unresolvedRuleIDs: structure.unresolvedRuleIDs,
                    notApplicableRuleIDs: structure.notApplicableRuleIDs,
                    effectiveRuleCount: structure.effectiveRuleCount,
                    unmappedRuleCount: structure.unmappedRuleCount - plan.findings.count,
                    unresolvedReferenceCount: structure.unresolvedReferenceCount,
                    requiredImposedProfiles: structure.requiredImposedProfiles,
                    unresolvedProfileReferenceIDs: structure.unresolvedProfileReferenceIDs
                )
            }

            func matches(_ structure: StructuralProfileEvidence) -> Bool {
                structure.identity == identity && plan.matches(structure, additions: plan.findings)
            }
        }

        private static let rootMembers: Set<String> = [
            "resourceType", "id", "meta", "extension", "target", "occurredDateTime", "occurredPeriod",
            "recorded", "activity", "agent", "entity"
        ]
        private static let entityMembers: Set<String> = ["role", "what", "agent"]

        let prerequisites: [Finding]
        let findings: [Finding]
        let references: [Reference]

        var ruleIDs: Set<Int> { Set(findings.map(\.rule.id)) }
        var linkedRuleIDs: Set<Int> { Set(prerequisites.map(\.rule.id)).union(ruleIDs) }

        static func prove(
            _ root: [String: LosslessJSONValue], typed: Provenance, structure: StructuralProfileEvidence
        ) -> Proof? {
            let identity = structure.identity
            let facts = GeneratedProvenanceValidation.self
            guard let plan = GeneratedProfileValidation.activeConversionLogicalSources[identity],
                  structure.unmappedRuleCount >= plan.findings.count,
                  plan.matches(structure, additions: []),
                  root.keys.allSatisfy(rootMembers.contains),
                  root["resourceType"]?.hasExactString("Provenance") == true,
                  let meta = root["meta"]?.object, meta.count == 1,
                  let profiles = meta["profile"]?.array, profiles.count == 1,
                  profiles[0].hasExactString(identity[1]),
                  let entities = root["entity"]?.array, entities.count == 1,
                  let entity = entities[0].object, entity.keys.allSatisfy(entityMembers.contains),
                  entity["role"]?.hasExactString(facts.entityRole) == true,
                  let what = entity["what"]?.object, what.count == 1,
                  let identifier = what["identifier"]?.object, identifier.count == 3,
                  let system = identifier["system"]?.string, InheritedInvariantEvaluator.literalAbsoluteURL(system),
                  let value = identifier["value"]?.string, value.utf8.prefix(257).count <= 256,
                  ExchangeIdentity.isCanonicalOpaqueIdentifierValue(value),
                  let type = identifier["type"]?.object, type.count == 1,
                  let codings = type["coding"]?.array, codings.count == 1,
                  let coding = codings[0].object, coding.count == 2,
                  coding["system"]?.hasExactString(facts.sourceRecord.system) == true,
                  coding["code"]?.hasExactString(facts.sourceRecord.code) == true,
                  aligns(typed, writtenAgent: entity["agent"], system: system, value: value),
                  !_Concurrency.Task<Never, Never>.isCancelled else {
                return nil
            }
            return Proof(identity: identity, plan: plan)
        }

        private static func alignsSourceAgent(_ field: LosslessJSONValue?, typed: [ProvenanceAgent]) -> Bool {
            guard let field else {
                return typed.isEmpty
            }
            let author = GeneratedProvenanceValidation.author
            guard typed.count == 1, let typedAgent = typed.first,
                  let agents = field.array, agents.count == 1, let agent = agents[0].object, agent.count == 2,
                  agent["type"]?.object?.count == 1,
                  let codings = agent["type"]?.object?["coding"]?.array, codings.count == 1, codings[0].isLiteralCoding,
                  RequiredBindingEvaluator.literalConceptSelection(agent["type"], system: author.system, code: author.code) == .member,
                  let typedCodings = typedAgent.type?.coding, typedCodings.count == 1, let typedCoding = typedCodings.first,
                  typedCoding.system?.value?.url.absoluteString.utf8.elementsEqual(author.system.utf8) == true,
                  typedCoding.code?.value?.string.utf8.elementsEqual(author.code.utf8) == true,
                  let who = agent["who"]?.object, who.count == 1,
                  let reference = who["reference"]?.string, !reference.isEmpty,
                  typedAgent.who.reference?.value?.string.utf8.elementsEqual(reference.utf8) == true else {
                return false
            }
            return true
        }

        // ExchangeGraph has already validated the typed source record identity at this entry.
        // Bind the original literal to those same typed fields without decoding an Identifier again.
        private static func aligns(_ provenance: Provenance, writtenAgent: LosslessJSONValue?, system: String, value: String) -> Bool {
            let role = GeneratedProvenanceValidation.sourceRecord
            guard let entities = provenance.entity, entities.count == 1, let entity = entities.first,
                  entity.role.value == .source, entity.what.reference == nil,
                  alignsSourceAgent(writtenAgent, typed: entity.agent ?? []),
                  let identifier = entity.what.identifier,
                  identifier.system?.value?.url.absoluteString.utf8.elementsEqual(system.utf8) == true,
                  identifier.value?.value?.string.utf8.elementsEqual(value.utf8) == true,
                  let codings = identifier.type?.coding, codings.count == 1, let coding = codings.first else {
                return false
            }
            return coding.system?.value?.url.absoluteString.utf8.elementsEqual(role.system.utf8) == true
                && coding.code?.value?.string.utf8.elementsEqual(role.code.utf8) == true
        }

        private func matches(_ structure: StructuralProfileEvidence, additions: [Finding]) -> Bool {
            let linked = linkedRuleIDs
            guard structure.inventorySHA256 == GeneratedProfileValidation.activeConversionCoverage,
                  linked.isDisjoint(with: structure.unresolvedRuleIDs),
                  linked.isDisjoint(with: structure.notApplicableRuleIDs),
                  !structure.invariantFindings.contains(where: { linked.contains($0.rule.id) }) else {
                return false
            }
            let expected = prerequisites + additions
            let actual = structure.findings.filter { linked.contains($0.rule.id) }
            return actual.count == expected.count && actual.sorted { $0.rule.id < $1.rule.id } == expected.sorted {
                $0.rule.id < $1.rule.id
            }
        }
    }
}
