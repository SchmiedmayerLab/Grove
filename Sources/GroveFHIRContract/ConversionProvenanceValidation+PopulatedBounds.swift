//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension ConversionProvenanceValidation {
    private typealias Original = InheritedInvariantEvaluator
    private typealias WrittenObject = [String: LosslessJSONValue]
    private typealias Count = (parents: AdmissionOccurrencePath, count: Int)
    struct AgentOccurrence {
        let agent: InheritedInvariantEvaluator.Occurrence
        let path: AdmissionOccurrencePath
        let references: [InheritedInvariantEvaluator.Occurrence]
    }

    enum PopulatedField: Hashable, Sendable {
        case extensions, recordVersion, occurred, agentWho, assemblerType, assemblerWho
    }

    private static let occurredMember = Original.Member(
        logical: "occurred",
        choice: true,
        knownNames: ["occurredPeriod", "_occurredPeriod", "occurredDateTime", "_occurredDateTime"],
        arms: [objectArm("occurredPeriod", "Period"), dateTimeArm("occurredDateTime")]
    )

    /// Adds report evidence after the existing readers have had first claim on each rule.
    static func addPopulatedBounds(
        in root: [String: LosslessJSONValue], to structure: StructuralProfileEvidence
    ) -> StructuralProfileEvidence {
        let inventory = GeneratedProfileValidation.activeConversionCoverage
        guard structure.inventorySHA256 == inventory, BundleRuleAttributionCatalog.inventorySHA256 == inventory,
              let claim = BundleRuleEvidence.Recorder.singleClaim(root),
              let selected = BundleRuleAttributionCatalog.profile(canonical: claim),
              selected.identity == structure.identity,
              selected.effectiveRuleCount == structure.effectiveRuleCount,
              let bounds = GeneratedProfileValidation.activeConversionPopulatedBounds[selected.identity],
              let definition = GeneratedProfileValidation.structuralProfiles[selected.identity],
              root["resourceType"]?.hasExactString("Provenance") == true,
              root["_resourceType"] == nil, root["_meta"] == nil,
              StructuralRuleEvaluator.modifierContextIsKnown(.object(root)), !Task.isCancelled else {
            return structure
        }

        return recordPopulatedEvidence(in: root, structure: structure, bounds: bounds, canonicalIdentity: definition.canonicalIdentity)
    }

    private static func recordPopulatedEvidence(
        in root: WrittenObject,
        structure: StructuralProfileEvidence,
        bounds: [PopulatedField: [StructuralRuleEvaluator.Rule]],
        canonicalIdentity: String
    ) -> StructuralProfileEvidence {
        let prior = Set(structure.findings.map(\.rule.id) + structure.invariantFindings.map(\.rule.id)
            + structure.unresolvedRuleIDs + structure.notApplicableRuleIDs)
        var findings: [StructuralProfileEvidence.Finding] = []
        var mapped = 0
        func record(_ field: PopulatedField, _ counts: [Count]) {
            guard !counts.isEmpty else {
                return
            }
            for rule in bounds[field] ?? [] where !prior.contains(rule.id) {
                let rows = counts.compactMap {
                    StructuralRuleEvaluator.evaluateBound(rule, count: $0.count, literalShape: true, parents: $0.parents)
                }
                guard rows.count == counts.count else {
                    continue
                }
                findings += rows.map { $0.evidence(canonicalProfile: canonicalIdentity) }
                mapped += 1
            }
        }

        var invariants: [InheritedInvariantFinding] = []
        readPopulatedCounts(root, record: record) { agents, assemblerIndex, remaining in
            guard let shape = GeneratedProfileValidation.activeConversionAgentShapes[structure.identity],
                  prior.isDisjoint(with: shape.ruleIDs),
                  let evidence = shape.evaluate(
                      agents: agents, assemblerIndex: assemblerIndex, remaining: &remaining
                  ) else {
                return
            }
            findings += evidence.structure
            invariants = evidence.invariants
            mapped += shape.ruleIDs.count
        }
        guard mapped > 0, mapped <= structure.unmappedRuleCount, !Task.isCancelled else {
            return structure
        }
        return StructuralProfileEvidence(
            identity: structure.identity,
            inventorySHA256: structure.inventorySHA256,
            findings: structure.findings + findings,
            invariantFindings: structure.invariantFindings + invariants,
            unresolvedRuleIDs: structure.unresolvedRuleIDs,
            notApplicableRuleIDs: structure.notApplicableRuleIDs,
            effectiveRuleCount: structure.effectiveRuleCount,
            unmappedRuleCount: structure.unmappedRuleCount - mapped,
            unresolvedReferenceCount: structure.unresolvedReferenceCount,
            requiredImposedProfiles: structure.requiredImposedProfiles,
            unresolvedProfileReferenceIDs: structure.unresolvedProfileReferenceIDs
        )
    }

    private static func readPopulatedCounts(
        _ root: WrittenObject,
        record: (PopulatedField, [Count]) -> Void,
        observeAgents: ([AgentOccurrence], Int, inout Int) -> Void
    ) {
        var remaining = StructuralRuleEvaluator.occurrenceBudget
        recordExtensionBounds(root, remaining: &remaining, record: record)
        if let count = occurredCount(root, remaining: &remaining) {
            record(.occurred, [(.init(), count)])
        }
        recordAgentBounds(root, remaining: &remaining, record: record, observe: observeAgents)
    }

    private static func objectArm(_ name: String, _ type: String, repeating: Bool = false) -> Original.Arm {
        .init(name: name, repeating: repeating, wireKind: .object, representation: .object, typeCode: type, shape: nil)
    }

    private static func dateTimeArm(_ name: String) -> Original.Arm {
        .init(name: name, repeating: false, wireKind: .string, representation: .primitive, typeCode: "dateTime", shape: nil)
    }

    private static func recordExtensionBounds(
        _ root: WrittenObject, remaining: inout Int, record: (PopulatedField, [Count]) -> Void
    ) {
        let arm = objectArm("extension", "Extension", repeating: true)
        guard case .known(let extensions) = arm.read(root, remaining: &remaining, allowEmptyObject: false) else {
            return
        }
        var located: [Original.Located] = []
        for occurrence in extensions {
            guard provesExtensionPayload(occurrence.members, remaining: &remaining),
                  let index = AdmissionOccurrencePath().appending(occurrence.index) else {
                return
            }
            located.append(.init(indices: index, occurrence: occurrence))
        }
        guard case .known(let versions) = Original.selectURLSlice(located, url: GeneratedProvenanceValidation.recordVersionURL) else {
            return
        }
        record(.extensions, [(.init(), extensions.count)])
        record(.recordVersion, [(.init(), versions.count)])
    }

    private static func provesExtensionPayload(_ members: WrittenObject, remaining: inout Int) -> Bool {
        // This lane proves simple literal, value-bearing extensions. Nested payloads defer.
        let payload = GeneratedProfileValidation.inheritedInvariantMembers[GeneratedStaticObservationPresenceInvariants.extensionValueMember]
        guard members.keys.allSatisfy({ $0 == "url" || payload.knownNames.contains($0) }),
              case .known(let values) = payload.read(members, remaining: &remaining), values.count == 1,
              let value = values.first else {
            return false
        }
        if value.representation == .primitive {
            return value.hasValue && value.members.isEmpty
        }
        return value.typeCode == "Identifier" && value.members.count == 3
            && value.members["system"]?.string.map(Original.literalAbsoluteURL) == true
            && value.members["value"]?.string?.isEmpty == false
            && RequiredBindingEvaluator.IdentifierSlice.discriminator(value.members) != nil
    }

    private static func occurredCount(_ root: WrittenObject, remaining: inout Int) -> Int? {
        guard case .known(let choices) = occurredMember.read(root, remaining: &remaining) else {
            return nil
        }
        guard let choice = choices.first else {
            return 0
        }
        if choice.representation == .primitive {
            return choice.hasValue && choice.members.isEmpty ? 1 : nil
        }
        guard !choice.members.isEmpty, choice.members.keys.allSatisfy({ $0 == "start" || $0 == "end" }) else {
            return nil
        }
        for name in choice.members.keys {
            guard dateTimeArm(name).provedPrimitiveValue(choice.members[name] ?? .null) else {
                return nil
            }
        }
        return 1
    }

    private static func recordAgentBounds(
        _ root: WrittenObject,
        remaining: inout Int,
        record: (PopulatedField, [Count]) -> Void,
        observe: ([AgentOccurrence], Int, inout Int) -> Void
    ) {
        let arm = objectArm("agent", "BackboneElement", repeating: true)
        guard case .known(let agents) = arm.read(root, remaining: &remaining, allowEmptyObject: false) else {
            return
        }
        let literalAgents: [AgentOccurrence] = agents.compactMap { agent in
            guard let parents = AdmissionOccurrencePath().appending(agent.index),
                  case .known(let references) = literalWho(agent.members, remaining: &remaining) else {
                return nil
            }
            return .init(agent: agent, path: parents, references: references)
        }
        if literalAgents.count == agents.count {
            record(.agentWho, literalAgents.map { ($0.path, $0.references.count) })
        }

        let partition = StructuralRuleEvaluator.EmptyPartition(closed: false, selectors: [
            .pattern(field: "type", system: GeneratedProvenanceValidation.assembler.system, code: GeneratedProvenanceValidation.assembler.code)
        ])
        guard case .known(let membership) = partition.classify(agents, remaining: &remaining) else {
            return
        }
        let assemblers = zip(agents, membership).compactMap { agent, match in match == 0 ? agent : nil }
        guard assemblers.count == 1, let assembler = assemblers.first,
              let parents = AdmissionOccurrencePath().appending(assembler.index) else {
            return
        }
        // Exact slice membership already proved a singleton literal CodeableConcept at type.
        record(.assemblerType, [(parents, 1)])
        if let who = literalAgents.first(where: { $0.agent.index == assembler.index }) {
            record(.assemblerWho, [(who.path, who.references.count)])
        }
        if literalAgents.count == agents.count {
            observe(literalAgents, assembler.index, &remaining)
        }
    }

    private static func literalWho(_ agent: WrittenObject, remaining: inout Int) -> Original.ReadResult {
        let arm = objectArm("who", "Reference")
        guard case .known(let references) = arm.read(agent, remaining: &remaining, allowEmptyObject: false) else {
            return .unresolved
        }
        guard let reference = references.first else {
            return .known([])
        }
        // Prove the producer's literal Reference shape without inspecting its target.
        let members = reference.members
        guard members.keys.allSatisfy({ $0 == "reference" || $0 == "type" }),
              members["reference"]?.string?.isEmpty == false,
              members["type"].map({ $0.string?.isEmpty == false }) ?? true else {
            return .unresolved
        }
        return .known(references)
    }
}
