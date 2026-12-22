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
    struct OccurrencePlan: Equatable, Sendable {
        typealias Finding = StructuralProfileEvidence.Finding
        typealias Reference = BundleRuleEvidence.ReferenceObligation.Reference

        struct Proof {
            fileprivate let identity: [String]
            fileprivate let plan: OccurrencePlan

            var references: [Reference] { plan.references }
            var identifierCopy: BundleRuleEvidence.RecordVersionIdentifierCopy? { plan.identifierCopy }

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

        let prerequisites: [Finding]
        let invariantPrerequisites: [InheritedInvariantFinding]
        let findings: [Finding]
        let references: [Reference]
        let identifierCopy: BundleRuleEvidence.RecordVersionIdentifierCopy?

        var ruleIDs: Set<Int> { Set(findings.map(\.rule.id)) }
        var linkedRuleIDs: Set<Int> {
            ruleIDs.union(prerequisites.map(\.rule.id)).union(invariantPrerequisites.map(\.rule.id))
        }

        init(
            prerequisites: [Finding],
            invariantPrerequisites: [InheritedInvariantFinding],
            findings: [Finding],
            references: [Reference],
            identifierCopy: BundleRuleEvidence.RecordVersionIdentifierCopy? = nil
        ) {
            self.prerequisites = prerequisites
            self.invariantPrerequisites = invariantPrerequisites
            self.findings = findings
            self.references = references
            self.identifierCopy = identifierCopy
        }

        static func hasNoBindingClaims(_ bindings: RequiredBindingProfileEvidence, ruleIDs: Set<Int>) -> Bool {
            !bindings.findings.contains { ruleIDs.contains($0.ruleID) }
                && ruleIDs.isDisjoint(with: bindings.unresolvedRuleIDs)
                && ruleIDs.isDisjoint(with: bindings.notApplicableRuleIDs)
        }

        fileprivate func prove(in structure: StructuralProfileEvidence) -> Proof? {
            guard structure.unmappedRuleCount >= findings.count, matches(structure, additions: []) else {
                return nil
            }
            return Proof(identity: structure.identity, plan: self)
        }

        func accepts(
            _ proof: Proof?,
            profile: BundleRuleEvidence.Profile,
            structure: StructuralProfileEvidence,
            bindings: RequiredBindingProfileEvidence
        ) -> Bool {
            let ids = proof == nil ? ruleIDs : linkedRuleIDs
            guard !profile.findings.contains(where: { ids.contains($0.rule.id) }), Self.hasNoBindingClaims(bindings, ruleIDs: ids) else {
                return false
            }
            if let proof {
                return proof.plan == self && proof.matches(structure)
            }
            return !structure.findings.contains { ids.contains($0.rule.id) }
                && !structure.invariantFindings.contains { ids.contains($0.rule.id) }
        }

        private func matches(_ structure: StructuralProfileEvidence, additions: [Finding]) -> Bool {
            let linked = linkedRuleIDs
            guard structure.inventorySHA256 == GeneratedProfileValidation.activeConversionCoverage,
                  linked.isDisjoint(with: structure.unresolvedRuleIDs),
                  linked.isDisjoint(with: structure.notApplicableRuleIDs),
                  structure.invariantFindings.filter({ linked.contains($0.rule.id) }) == invariantPrerequisites else {
                return false
            }
            let expected = prerequisites + additions
            let actual = structure.findings.filter { linked.contains($0.rule.id) }
            return actual.count == expected.count && actual.sorted { $0.rule.id < $1.rule.id } == expected.sorted {
                $0.rule.id < $1.rule.id
            }
        }
    }

    enum LogicalSource {
        typealias Proof = OccurrencePlan.Proof

        private static let rootMembers: Set<String> = [
            "resourceType", "id", "meta", "extension", "target", "occurredDateTime", "occurredPeriod",
            "recorded", "activity", "agent", "entity"
        ]
        private static let entityMembers: Set<String> = ["role", "what", "agent"]

        static func prove(
            _ root: [String: LosslessJSONValue], typed: Provenance, structure: StructuralProfileEvidence
        ) -> Proof? {
            let identity = structure.identity
            let facts = GeneratedProvenanceValidation.self
            guard let plan = GeneratedProfileValidation.activeConversionLogicalSources[identity],
                  let proof = plan.prove(in: structure),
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
            return proof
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
    }
}


extension ConversionProvenanceValidation {
    /// Diagnostic evidence for the sole, literal record-version Extension in an active, graph-validated entry.
    enum RecordVersionExtension {
        static func prove(
            in entry: [String: LosslessJSONValue], structure: StructuralProfileEvidence
        ) -> OccurrencePlan.Proof? {
            let identity = structure.identity
            let role = GeneratedProvenanceValidation.recordVersion
            guard let plan = GeneratedProfileValidation.activeConversionRecordVersions[identity],
                  let root = entry["resource"]?.object, root["_extension"] == nil,
                  root["resourceType"]?.hasExactString("Provenance") == true,
                  BundleRuleEvidence.Recorder.singleClaim(root)?.utf8.elementsEqual(identity[1].utf8) == true,
                  entry["_extension"] == nil,
                  BundleWrittenEntryChecks.hasExactIdentifierCopy(
                    identifier(in: root, url: GeneratedProvenanceValidation.recordVersionURL),
                    of: identifier(in: entry, url: BundleWrittenEntryChecks.entryKeyURL),
                    codingSystem: role.system,
                    code: role.code
                  ),
                  !_Concurrency.Task<Never, Never>.isCancelled else {
                return nil
            }
            // Reuse the existing slice bounds and ele-1/ext-1 results at offset zero.
            return plan.prove(in: structure)
        }

        private static func identifier(
            in object: [String: LosslessJSONValue], url: String
        ) -> LosslessJSONValue? {
            guard let extensions = object["extension"]?.array, extensions.count == 1,
                  let item = extensions.first?.object, item.count == 2,
                  item["url"]?.hasExactString(url) == true else {
                return nil
            }
            return item["valueIdentifier"]
        }
    }
}


extension ConversionProvenanceValidation {
    struct RootAgentBindings: Sendable {
        struct Binding: Sendable {
            let rule: ProfileRuleIdentity
            let reference: BundleRuleEvidence.ReferenceObligation.Reference

            func finding(at indices: [Int]) -> StructuralProfileEvidence.Finding {
                .init(
                    rule: rule,
                    passed: true,
                    occurrenceCount: indices.count,
                    parentIndices: [],
                    failedOccurrenceIndices: [],
                    selectedOccurrenceIndices: indices
                )
            }
        }

        let aggregate: Binding
        let slice: Binding
        let nonDeviceTargets: [OccurrencePlan.Reference]

        private var ruleIDs: Set<Int> { [aggregate.rule.id, slice.rule.id] }

        private static func matches(
            _ written: LosslessJSONValue, typed: ProvenanceAgent, expected: GeneratedProvenanceValidation.Coding
        ) -> Bool {
            guard let concept = written.object?["type"]?.object, concept.count == 1,
                  let codings = concept["coding"]?.array, codings.count == 1, let coding = codings.first?.object,
                  coding.keys.allSatisfy({ $0 == "system" || $0 == "code" || $0 == "display" }),
                  coding["system"]?.hasExactString(expected.system) == true,
                  coding["code"]?.hasExactString(expected.code) == true,
                  let typedCodings = typed.type?.coding, typedCodings.count == 1, let typedCoding = typedCodings.first,
                  typedCoding.version == nil,
                  typedCoding.system?.value?.url.absoluteString.utf8.elementsEqual(expected.system.utf8) == true,
                  typedCoding.code?.value?.string.utf8.elementsEqual(expected.code.utf8) == true else {
                return false
            }
            if let display = coding["display"] {
                return display.hasExactString(expected.display)
                    && typedCoding.display?.value?.string.utf8.elementsEqual(expected.display.utf8) == true
            }
            return typedCoding.display == nil
        }

        private func plan(at indices: (all: [Int], assembler: Int), includesAggregate: Bool) -> OccurrencePlan {
            let findings = (includesAggregate ? [aggregate.finding(at: indices.all)] : []) + [slice.finding(at: [indices.assembler])]
            let references = (includesAggregate ? [aggregate.reference] : []) + [slice.reference]
            return .init(prerequisites: [], invariantPrerequisites: [], findings: findings, references: references)
        }

        func prove(
            in root: [String: LosslessJSONValue],
            typed: Provenance,
            structure: StructuralProfileEvidence,
            bindings: RequiredBindingProfileEvidence
        ) -> OccurrencePlan.Proof? {
            guard structure.identity.count == 3,
                  BundleWrittenEntryChecks.hasProfileOnlyMeta(in: root, canonical: structure.identity[1]),
                  typed.meta?.profile?.count == 1,
                  let claim = typed.meta?.profile?.first?.value, claim.version == nil,
                  claim.url.absoluteString.utf8.elementsEqual(structure.identity[1].utf8),
                  let shape = GeneratedProfileValidation.activeConversionAgentShapes[structure.identity],
                  let indices = shape.bindingIndices(in: structure),
                  let written = root["agent"]?.array, written.count == typed.agent.count,
                  indices.all.elementsEqual(written.indices),
                  OccurrencePlan.hasNoBindingClaims(bindings, ruleIDs: ruleIDs),
                  Self.matches(
                      written[indices.assembler], typed: typed.agent[indices.assembler], expected: GeneratedProvenanceValidation.assembler
                  ),
                  !_Concurrency.Task<Never, Never>.isCancelled else {
                return nil
            }
            // The generator verifies both literal codes in the exact, single-system ValueSet.
            let aggregate = indices.all.allSatisfy { offset in
                offset == indices.assembler
                    || Self.matches(written[offset], typed: typed.agent[offset], expected: GeneratedProvenanceValidation.author)
            }
            return plan(at: indices, includesAggregate: aggregate).prove(in: structure)
        }

        func accepts(
            _ proof: OccurrencePlan.Proof?,
            profile: BundleRuleEvidence.Profile,
            structure: StructuralProfileEvidence,
            bindings: RequiredBindingProfileEvidence,
            shape: AgentShape
        ) -> Bool {
            let actual = structure.findings.filter { ruleIDs.contains($0.rule.id) }
            guard OccurrencePlan.hasNoBindingClaims(bindings, ruleIDs: ruleIDs),
                  !profile.findings.contains(where: { ruleIDs.contains($0.rule.id) }),
                  !structure.invariantFindings.contains(where: { ruleIDs.contains($0.rule.id) }) else {
                return false
            }
            guard let proof else {
                return actual.isEmpty
            }
            guard let indices = shape.bindingIndices(in: structure) else {
                return false
            }
            let expected = plan(at: indices, includesAggregate: actual.contains { $0.rule.id == aggregate.rule.id })
            return expected.accepts(proof, profile: profile, structure: structure, bindings: bindings)
        }
    }

    /// Proof of the original activity concept and datatype in a checked active conversion entry.
    static func activityProof(
        in root: [String: LosslessJSONValue], typed: Provenance, structure: StructuralProfileEvidence
    ) -> OccurrencePlan.Proof? {
        let expected = GeneratedProvenanceValidation.activity
        guard structure.identity.count == 3,
              let plan = GeneratedProfileValidation.activeConversionActivities[structure.identity],
              BundleWrittenEntryChecks.hasProfileOnlyMeta(in: root, canonical: structure.identity[1]),
              let profiles = typed.meta?.profile, profiles.count == 1,
              let canonical = profiles.first?.value, canonical.version == nil,
              canonical.url.absoluteString.utf8.elementsEqual(structure.identity[1].utf8),
              root["_activity"] == nil,
              let written = root["activity"]?.object, written.count == 1,
              let codings = written["coding"]?.array, codings.count == 1,
              let coding = codings.first?.object, coding.count == 3,
              coding["system"]?.hasExactString(expected.system) == true,
              coding["code"]?.hasExactString(expected.code) == true,
              coding["display"]?.hasExactString(expected.display) == true,
              let typedCodings = typed.activity?.coding, typedCodings.count == 1,
              typedCodings.first?.display?.value?.string.utf8.elementsEqual(expected.display.utf8) == true,
              (try? ExchangeGraph.lifecycleKind(of: typed)) == .active,
              !_Concurrency.Task<Never, Never>.isCancelled else {
            return nil
        }
        return plan.prove(in: structure)
    }
}


extension BundleRuleEvidence.ConversionTimeReferences {
    typealias Plan = ConversionProvenanceValidation.OccurrencePlan

    struct Classification {
        let verified: [Plan.Reference]
        let inapplicable: [Plan.Reference]
        let proof: Plan.Proof?
    }

    func classify(_ root: [String: LosslessJSONValue], structure: StructuralProfileEvidence?) -> Classification {
        let result = classify(root)
        guard let plan = plan(for: result.verified), !plan.findings.isEmpty,
              let structure, structure.identity.count == 3,
              BundleWrittenEntryChecks.hasProfileOnlyMeta(in: root, canonical: structure.identity[1]),
              !_Concurrency.Task<Never, Never>.isCancelled else {
            return Classification(verified: result.verified, inapplicable: result.inapplicable, proof: nil)
        }
        return Classification(verified: result.verified, inapplicable: result.inapplicable, proof: plan.prove(in: structure))
    }

    private func plan(for verified: [Plan.Reference]) -> Plan? {
        guard let types else {
            return nil
        }
        let matches = [(occurredDateTime, types.occurred), (recorded, types.recorded)].filter { verified.contains($0.0) }
        return Plan(prerequisites: [], invariantPrerequisites: [], findings: matches.map(\.1), references: matches.map(\.0))
    }

    func accepts(
        _ proof: Plan.Proof?,
        profile: BundleRuleEvidence.Profile,
        structure: StructuralProfileEvidence,
        bindings: RequiredBindingProfileEvidence
    ) -> Bool {
        guard let types, let expected = plan(for: profile.verifiedReferences) else {
            return proof == nil
        }
        let ids: Set = [types.occurred.rule.id, types.recorded.rule.id]
        guard Plan.hasNoBindingClaims(bindings, ruleIDs: ids),
              !profile.findings.contains(where: { ids.contains($0.rule.id) }),
              !structure.invariantFindings.contains(where: { ids.contains($0.rule.id) }),
              !structure.findings.contains(where: { ids.contains($0.rule.id) && !expected.ruleIDs.contains($0.rule.id) }) else {
            return false
        }
        return expected.accepts(proof, profile: profile, structure: structure, bindings: bindings)
    }
}
