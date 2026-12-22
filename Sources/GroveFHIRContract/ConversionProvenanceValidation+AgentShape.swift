//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension ConversionProvenanceValidation {
    struct AgentShape: Sendable {
        typealias Original = InheritedInvariantEvaluator

        struct Field: Sendable {
            let shape: Int
            let invariant: Original.Rule
            let fingerprint: String
            let type: ProfileRuleIdentity?
            let datatype: BundleRuleEvidence.ReferenceObligation.Reference

            var elementRule: ProfileRuleIdentity { .init(id: invariant.id, fingerprint: fingerprint) }

            func provesElement(_ occurrences: [Original.Located], remaining: inout Int) -> Bool {
                guard case .known(let outcomes) = Original.evaluateOccurrences(
                    occurrences, checks: [invariant], remaining: &remaining, detailed: true
                ) else {
                    return false
                }
                return !outcomes.isEmpty && outcomes.allSatisfy(\.passed)
            }

            func locate(_ occurrence: Original.Occurrence, at path: AdmissionOccurrencePath) -> Original.Located {
                .init(indices: path, occurrence: .init(
                    index: occurrence.index,
                    members: occurrence.members,
                    hasValue: occurrence.hasValue,
                    representation: occurrence.representation,
                    shape: shape,
                    typeCode: occurrence.typeCode
                ))
            }
        }

        let slicing: ProfileRuleIdentity
        let agent: Field
        let type: Field
        let who: Field
        let assembler: Field
        let assemblerType: Field
        let assemblerWho: Field

        private var fields: [Field] { [agent, type, who, assembler, assemblerType, assemblerWho] }

        var ruleIDs: [Int] {
            [slicing.id] + fields.map(\.invariant.id) + fields.compactMap(\.type?.id)
        }

        // The partition checked the singleton Coding and its literal system and code. The shared
        // who reader closed the Reference members. Check the remaining literal and Element shapes here.
        private static func literalType(_ agent: Original.Occurrence) -> Original.Occurrence? {
            guard let type = agent.members["type"]?.object, type.count == 1,
                  let coding = type["coding"]?.array?.first?.object,
                  coding.keys.allSatisfy({ $0 == "system" || $0 == "code" || $0 == "display" }) else {
                return nil
            }
            let display = Original.Arm(
                name: "display", repeating: false, wireKind: .string, representation: .primitive, typeCode: "string", shape: nil
            )
            guard coding["display"].map(display.provedPrimitiveValue) ?? true else {
                return nil
            }
            return .init(index: 0, members: type, hasValue: false, representation: .object, shape: nil, typeCode: "CodeableConcept")
        }

        func evaluate(
            agents: [AgentOccurrence], assemblerIndex: Int, remaining: inout Int
        ) -> (structure: [StructuralProfileEvidence.Finding], invariants: [InheritedInvariantFinding])? {
            var agentOccurrences: [Original.Located] = []
            var types: [Original.Located] = []
            var references: [Original.Located] = []
            for original in agents {
                guard original.agent.members.count == 2, let reference = original.references.first,
                      let literal = reference.members["reference"]?.string, literal.utf8.first != 0x23,
                      let type = Self.literalType(original.agent), let childPath = original.path.appending(0) else {
                    return nil
                }
                agentOccurrences.append(agent.locate(original.agent, at: original.path))
                types.append(self.type.locate(type, at: childPath))
                references.append(self.who.locate(reference, at: childPath))
            }
            // The slice inherits the same R4 shapes and ele-1 predicate as the aggregate.
            // Select from the proved occurrences using the index supplied by the bounds reader.
            guard agentOccurrences.indices.contains(assemblerIndex),
                  agent.provesElement(agentOccurrences, remaining: &remaining),
                  type.provesElement(types, remaining: &remaining),
                  who.provesElement(references, remaining: &remaining) else {
                return nil
            }
            let groups: [(Field, [Original.Located])] = [
                (agent, agentOccurrences),
                (type, types),
                (who, references),
                (assembler, [agentOccurrences[assemblerIndex]]),
                (assemblerType, [types[assemblerIndex]]),
                (assemblerWho, [references[assemblerIndex]])
            ]
            var structure = [structuralFinding(slicing, occurrences: agentOccurrences)]
            var invariants: [InheritedInvariantFinding] = []
            for (field, occurrences) in groups {
                invariants += occurrences.map { .init(rule: field.elementRule, occurrenceIndices: $0.indices.indices, passed: true) }
                if let type = field.type {
                    structure.append(structuralFinding(type, occurrences: occurrences))
                }
            }
            return (structure, invariants)
        }

        private func structuralFinding(
            _ rule: ProfileRuleIdentity, occurrences: [Original.Located]
        ) -> StructuralProfileEvidence.Finding {
            .init(
                rule: rule,
                passed: true,
                occurrenceCount: occurrences.count,
                parentIndices: [],
                failedOccurrenceIndices: [],
                selectedOccurrenceIndices: occurrences.map { $0.indices[0] }
            )
        }

        func verifiedReferences(in structure: StructuralProfileEvidence, identity: [String]) -> [BundleRuleEvidence.ReferenceObligation.Reference] {
            guard structure.identity == identity, bindingIndices(in: structure) != nil else {
                return []
            }
            return fields.map(\.datatype)
        }

        func bindingIndices(in structure: StructuralProfileEvidence) -> (all: [Int], assembler: Int)? {
            guard structure.inventorySHA256 == GeneratedProfileValidation.activeConversionCoverage,
                  !ruleIDs.contains(where: { structure.unresolvedRuleIDs.contains($0) || structure.notApplicableRuleIDs.contains($0) }) else {
                return nil
            }
            let aggregate = selectedIndices(for: agent.type, in: structure)
            let selected = selectedIndices(for: assembler.type, in: structure)
            guard !aggregate.isEmpty,
                  aggregate == Array(aggregate.indices),
                  selectedIndices(for: slicing, in: structure) == aggregate,
                  selectedIndices(for: type.type, in: structure) == aggregate,
                  selected.count == 1, let index = selected.first, aggregate.contains(index),
                  selectedIndices(for: assemblerType.type, in: structure) == selected,
                  matchesBounds(aggregate: aggregate, assembler: index, in: structure, identity: structure.identity) else {
                return nil
            }
            let aggregatePaths = aggregate.map { [$0] }
            let aggregateChildPaths = aggregate.map { [$0, 0] }
            let occurrences: [(Field, [[Int]])] = [
                (agent, aggregatePaths), (type, aggregateChildPaths), (who, aggregateChildPaths),
                (assembler, [[index]]), (assemblerType, [[index, 0]]), (assemblerWho, [[index, 0]])
            ]
            guard occurrences.allSatisfy({ field, paths in
                let rule = field.elementRule
                let findings = structure.invariantFindings.filter { $0.rule.id == rule.id }
                return findings.map(\.occurrenceIndices) == paths && findings.allSatisfy { $0.rule == rule && $0.passed }
            }) else {
                return nil
            }
            return (aggregate, index)
        }

        private func matchesBounds(
            aggregate: [Int], assembler: Int, in structure: StructuralProfileEvidence, identity: [String]
        ) -> Bool {
            guard let bounds = GeneratedProfileValidation.activeConversionPopulatedBounds[identity],
                  let definition = GeneratedProfileValidation.structuralProfiles[identity] else {
                return false
            }
            let expected: [(PopulatedField, [[Int]])] = [
                (.agentWho, aggregate.map { [$0] }), (.assemblerType, [[assembler]]), (.assemblerWho, [[assembler]])
            ]
            return expected.allSatisfy { field, paths in
                guard let rules = bounds[field], rules.count == 2 else {
                    return false
                }
                return rules.allSatisfy { bound in
                    let rule = bound.identity(canonicalProfile: definition.canonicalIdentity)
                    let findings = structure.findings.filter { $0.rule.id == rule.id }
                    return findings.map(\.parentIndices) == paths && findings.allSatisfy {
                        $0.rule == rule && $0.passed && $0.occurrenceCount == 1
                            && $0.failedOccurrenceIndices.isEmpty && $0.selectedOccurrenceIndices.isEmpty
                    }
                }
            }
        }

        private func selectedIndices(for rule: ProfileRuleIdentity?, in structure: StructuralProfileEvidence) -> [Int] {
            guard let rule else {
                return []
            }
            let findings = structure.findings.filter { $0.rule.id == rule.id }
            guard findings.count == 1, let finding = findings.first, finding.rule == rule, finding.passed,
                  finding.parentIndices.isEmpty, finding.failedOccurrenceIndices.isEmpty,
                  finding.occurrenceCount == finding.selectedOccurrenceIndices.count else {
                return []
            }
            return finding.selectedOccurrenceIndices
        }
    }
}
