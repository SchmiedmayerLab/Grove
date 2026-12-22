//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import ModelsR4
import Testing

@testable import GroveFHIRContract

struct ProvenancePopulatedBoundsTests {
    private struct Fixture: Sendable {
        let filename: String
        let entryIndex: Int
        let inputSHA256: String
        let ruleFingerprint: String
    }

    private static let rules: Set<Int> = [1516, 1517, 1524, 1525, 1543, 1544, 1615, 1616, 1649, 1650, 1662, 1663]
    private static let shapeRules: Set<Int> = [1577, 1582, 1583, 1602, 1606, 1613, 1623, 1628, 1647, 1653, 1660]
    private static let activityRules: Set<Int> = [1575, 1576]
    private static let whoRules: Set<Int> = [1615, 1616, 1662, 1663]
    private static let assemblerRules: Set<Int> = [1649, 1650, 1662, 1663]
    private static let corpus = ProcessInfo.processInfo.environment["GROVE_PROVENANCE_POPULATED_BOUNDS_DIR"]

    private static let fixtures: [Fixture] = [
        .init(
            filename: "healthkit-retained.json",
            entryIndex: 9,
            inputSHA256: "f394fba24dcb14c40112ccbeeb049bc83d9f667a5e076ad7395e155ccb15b854",
            ruleFingerprint: "30751368e65802d89c20337b152fecd032ea857fcc7ff6dfef66703cdc5dd046"
        ),
        .init(
            filename: "withings-serving-heart-rate.json",
            entryIndex: 3,
            inputSHA256: "db49626c2f503b65a3202417808a15dc28a2f68a8bdd367c6589a31811e2a463",
            ruleFingerprint: "9b276e9920c8dd12996e08db993c7444324174d208c385c85b1bd89d70b8e934"
        ),
        .init(
            filename: "withings-serving-blood-pressure.json",
            entryIndex: 3,
            inputSHA256: "5392ea0ab7fa2646b285847c50f274788d8800c355d44a16cf746bbc39d6dc78",
            ruleFingerprint: "9b276e9920c8dd12996e08db993c7444324174d208c385c85b1bd89d70b8e934"
        )
    ]

    private static let original = Data("""
    {
      "resourceType": "Provenance",
      "meta": {"profile": ["https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-conversion-provenance"]},
      "extension": [{
        "url": "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-record-version",
        "valueIdentifier": {
          "type": {"coding": [{"system": "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role", "code": "record-version"}]},
          "system": "https://example.org/record-version",
          "value": "version"
        }
      }],
      "occurredDateTime": "2026-08-17T23:30:00Z",
      "agent": [
        {
          "type": {"coding": [{"system": "http://terminology.hl7.org/CodeSystem/provenance-participant-type", "code": "author"}]},
          "who": {"reference": "Device/author"}
        },
        {
          "type": {"coding": [{"system": "http://terminology.hl7.org/CodeSystem/provenance-participant-type", "code": "assembler"}]},
          "who": {"reference": "Device/assembler"}
        }
      ]
    }
    """.utf8)

    @Test(.enabled(if: ProvenancePopulatedBoundsTests.corpus != nil), arguments: ProvenancePopulatedBoundsTests.fixtures)
    private func originalProducerBundles(_ fixture: Fixture) throws {
        let directory = try #require(Self.corpus)
        let input = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(fixture.filename))
        let digest = SHA256.hash(data: input)
        try #require(digest.map { String(format: "%02x", $0) }.joined() == fixture.inputSHA256)

        let graph = try ExchangeGraph(validating: input, kind: .active)
        let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspection.evidence)
        let provenance = try #require(evidence.provenances.first { $0.entryIndex == fixture.entryIndex })
        let structure = try #require(provenance.structure)
        let coverage = try #require(provenance.activeCoverage)
        let findings = structure.findings.filter { Self.rules.contains($0.rule.id) }
        #expect(evidence.bundleSHA256 == Data(digest))
        #expect(findings.count == Self.rules.count)
        #expect(Set(findings.map(\.rule.id)) == Self.rules)
        #expect(findings.allSatisfy { $0.passed && $0.occurrenceCount == 1 })
        #expect(findings.first { $0.rule.id == 1524 }?.rule.fingerprint == fixture.ruleFingerprint)
        #expect(Self.rules.isSubset(of: coverage.verifiedRuleIDs))
        #expect([1652, 1700].allSatisfy(coverage.verifiedRuleIDs.contains))
        #expect(Self.shapeRules.isSubset(of: coverage.verifiedRuleIDs))
        let shapeRuleIDs = (structure.findings.map(\.rule.id) + structure.invariantFindings.map(\.rule.id)).filter(Self.shapeRules.contains)
        #expect(shapeRuleIDs.count == Self.shapeRules.count)
        let agentReferences: Set = [360, 373, 374, 381, 394, 395]
        let verifiedReferences = try #require(provenance.profile?.verifiedReferences)
        #expect(verifiedReferences.filter { agentReferences.contains($0.id) }.map(\.id) == agentReferences.sorted())
        let excluded = try #require(provenance.profile?.inapplicableReferences.filter { (376...380).contains($0.id) })
        #expect(excluded.map(\.id) == Array(376...380))
        #expect(Set([1617, 1665]).isSubset(of: coverage.unresolvedRuleIDs))
        let source = try #require(GeneratedProfileValidation.activeConversionLogicalSources[structure.identity])
        #expect(source.ruleIDs == [1736, 1761, 1762, 1768])
        #expect(source.references.map(\.id) == [435, 439, 444, 446, 449])
        #expect(verifiedReferences.filter { source.references.map(\.id).contains($0.id) } == source.references)
        #expect(structure.findings.filter { source.ruleIDs.contains($0.rule.id) } == source.findings)
        #expect(source.prerequisites.allSatisfy(structure.findings.contains))
        #expect(source.ruleIDs.isSubset(of: coverage.verifiedRuleIDs))
        let version = try #require(GeneratedProfileValidation.activeConversionRecordVersions[structure.identity])
        #expect(version.ruleIDs == [1518, 1519])
        #expect(version.invariantPrerequisites.map(\.rule.id) == [1521, 1522])
        #expect(version.invariantPrerequisites.allSatisfy(structure.invariantFindings.contains))
        #expect(version.linkedRuleIDs.isSubset(of: coverage.verifiedRuleIDs))
        #expect(version.references.map(\.id) == [453, 454])
        #expect(structure.findings.filter { version.ruleIDs.contains($0.rule.id) } == version.findings)
        #expect(version.findings.allSatisfy { $0.selectedOccurrenceIndices == [0] })
        #expect(verifiedReferences.filter { [453, 454].contains($0.id) } == version.references)
        #expect(coverage.unresolvedRuleIDs.contains(1527) && coverage.unresolvedReferenceIDs.contains(455))
        let activity = try #require(GeneratedProfileValidation.activeConversionActivities[structure.identity])
        #expect(activity.ruleIDs == Self.activityRules)
        #expect(structure.findings.filter { Self.activityRules.contains($0.rule.id) } == activity.findings)
        #expect(Self.activityRules.isSubset(of: coverage.verifiedRuleIDs))
        #expect(verifiedReferences.filter { $0.id == 359 } == activity.references)
        #expect(coverage.unresolvedRuleIDs.contains(1569) && coverage.unresolvedReferenceIDs.contains(358))
        let types = try #require(GeneratedProfileValidation.activeConversionTimeReferences[structure.identity]?.types)
        #expect(structure.findings.filter { [1546, 1552].contains($0.rule.id) } == [types.occurred, types.recorded])
        #expect(Set([1546, 1552]).isSubset(of: coverage.verifiedRuleIDs))
        let agent = try #require(GeneratedProfileValidation.activeConversionRootAgentBindings[structure.identity])
        #expect(excluded == agent.nonDeviceTargets)
        #expect(structure.findings.filter { [1601, 1646].contains($0.rule.id) } == [
            agent.aggregate.finding(at: [0]), agent.slice.finding(at: [0])
        ])
        #expect(Set([1601, 1646]).isSubset(of: coverage.verifiedRuleIDs))
        #expect(verifiedReferences.filter { [372, 393].contains($0.id) } == [agent.aggregate.reference, agent.slice.reference])
        #expect(Set([1617, 1665, 13028]).isSubset(of: coverage.unresolvedRuleIDs))
        #expect(Set([375, 396, 3421]).isSubset(of: coverage.unresolvedReferenceIDs))
        #expect(coverage.unresolvedReferenceIDs.count == (fixture.entryIndex == 9 ? 25 : 15))
        #expect(Set([436, 445]).isSubset(of: coverage.unresolvedReferenceIDs))
        #expect(coverage.unresolvedRuleIDs.contains(1707))
        #expect(inspection.result == WearableProfileValidator.validate(graph: graph))
        #expect(inspection.result.outcome == .indeterminate && !evidence.complete)
    }

    @Test
    func distinguishesBoundFailuresFromAmbiguousShapes() throws {
        var root = try #require(LosslessJSONValue(parsing: Self.original).object)
        let extensions = try #require(root["extension"]?.array)
        let version = try #require(extensions.first)
        root["extension"] = .array([version, version])
        let agents = try #require(root["agent"]?.array)
        var assembler = try #require(agents[1].object)
        assembler.removeValue(forKey: "who")
        root["agent"] = .array([agents[0], .object(assembler)])

        let exact = try findings(in: root)
        #expect(exact.first { $0.rule.id == 1524 }?.passed == false)
        #expect(exact.first { $0.rule.id == 1524 }?.occurrenceCount == 2)
        #expect(exact.first { $0.rule.id == 1516 }?.passed == true)
        #expect(exact.first { $0.rule.id == 1525 }?.passed == true)
        #expect(exact.filter { $0.rule.id == 1616 }.map(\.parentIndices) == [[0], [1]])
        #expect(exact.first { $0.rule.id == 1663 }?.passed == false)
        #expect(exact.first { $0.rule.id == 1663 }?.parentIndices == [1])
        #expect(exact.first { $0.rule.id == 1649 }?.parentIndices == [1])

        var badURL = try #require(version.object)
        badURL["_url"] = .object(["id": .string("companion")])
        root["extension"] = .array([version, .object(badURL)])
        root["occurredPeriod"] = .object(["start": .string("2026-08-17T23:30:00Z")])
        assembler["who"] = .array([.object(["reference": .string("Device/assembler")])])
        root["agent"] = .array([agents[0], .object(assembler)])
        let malformed = try findings(in: root)
        #expect(Set(malformed.map(\.rule.id)) == [1649, 1650])

        assembler["_type"] = .object(["id": .string("companion")])
        root["agent"] = .array([agents[0], .object(assembler)])
        #expect(try findings(in: root).isEmpty)
    }

    @Test
    func countsOpenSiblingsAndAnExclusivePeriod() throws {
        var root = try #require(LosslessJSONValue(parsing: Self.original).object)
        let sibling: LosslessJSONValue = .object([
            "url": .string("https://example.org/other"),
            "valueString": .string("other")
        ])
        root["extension"] = .array([sibling])
        root.removeValue(forKey: "occurredDateTime")
        root["occurredPeriod"] = .object(["start": .string("2026-08-17T23:30:00Z")])
        let rows = try findings(in: root)
        #expect(rows.first { $0.rule.id == 1517 }?.occurrenceCount == 1)
        #expect(rows.first { $0.rule.id == 1525 }?.passed == false)
        #expect(rows.first { $0.rule.id == 1525 }?.occurrenceCount == 0)
        #expect(rows.first { $0.rule.id == 1543 }?.occurrenceCount == 1)
        #expect(rows.first { $0.rule.id == 1544 }?.passed == true)
    }

    @Test
    func modifierContextAndExactClaimGateEvidence() throws {
        var root = try #require(LosslessJSONValue(parsing: Self.original).object)
        let original = try findings(in: root)
        #expect(Self.rules.isSubset(of: original.map(\.rule.id)))
        #expect(Self.whoRules.isSubset(of: original.filter(\.passed).map(\.rule.id)))
        #expect(Self.assemblerRules.isSubset(of: original.filter { $0.parentIndices == [1] }.map(\.rule.id)))

        let structure = try baseStructure(root)
        root["_meta"] = .object(["id": .string("companion")])
        #expect(ConversionProvenanceValidation.addPopulatedBounds(in: root, to: structure) == structure)
        root.removeValue(forKey: "_meta")
        root["modifierExtension"] = .array([.object(["url": .string("https://example.org/modifier"), "valueBoolean": .boolean(true)])])
        #expect(ConversionProvenanceValidation.addPopulatedBounds(in: root, to: structure) == structure)
        root.removeValue(forKey: "modifierExtension")
        root["meta"] = .object(["profile": .array([.string("https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-conversion-provenance")])])
        #expect(ConversionProvenanceValidation.addPopulatedBounds(in: root, to: structure) == structure)
    }

    @Test
    func provesAgentShapeAtOriginalAssemblerIndex() throws {
        let root = try #require(LosslessJSONValue(parsing: Self.original).object)
        let shape = try agentShape(in: root)
        let structural = shape.findings.filter { Self.shapeRules.contains($0.rule.id) }
        #expect(structural.map(\.rule.id) == [1582, 1583, 1606, 1628, 1653])
        #expect(structural.first { $0.rule.id == 1583 }?.selectedOccurrenceIndices == [0, 1])
        #expect(structural.first { $0.rule.id == 1628 }?.selectedOccurrenceIndices == [1])
        let element = shape.invariantFindings.filter { Self.shapeRules.contains($0.rule.id) }
        #expect(element.filter { $0.rule.id == 1577 }.map(\.occurrenceIndices) == [[0], [1]])
        #expect(element.filter { $0.rule.id == 1613 }.map(\.occurrenceIndices) == [[0, 0], [1, 0]])
        #expect(element.first { $0.rule.id == 1623 }?.occurrenceIndices == [1])
        #expect(element.first { $0.rule.id == 1647 }?.occurrenceIndices == [1, 0])
        #expect(element.first { $0.rule.id == 1660 }?.occurrenceIndices == [1, 0])

        let descriptor = try #require(GeneratedProfileValidation.activeConversionAgentShapes[shape.identity])
        #expect(descriptor.verifiedReferences(in: shape, identity: shape.identity).count == 6)
        let aggregate = try #require(shape.invariantFindings.firstIndex { $0.rule.id == 1577 && $0.occurrenceIndices == [1] })
        let selected = try #require(shape.invariantFindings.firstIndex { $0.rule.id == 1660 })
        var omitted = shape.invariantFindings
        omitted.remove(at: aggregate)
        var duplicated = shape.invariantFindings
        duplicated[aggregate] = .init(rule: duplicated[aggregate].rule, occurrenceIndices: [0], passed: true)
        var displaced = shape.invariantFindings
        displaced[selected] = .init(rule: displaced[selected].rule, occurrenceIndices: [0, 0], passed: true)
        let movedSelection = shape.findings.map { finding in
            guard [1628, 1653].contains(finding.rule.id) else {
                return finding
            }
            return StructuralProfileEvidence.Finding(
                rule: finding.rule,
                passed: true,
                occurrenceCount: 1,
                parentIndices: [],
                failedOccurrenceIndices: [],
                selectedOccurrenceIndices: [0]
            )
        }
        let movedAssembler = shape.invariantFindings.map { finding in
            guard [1623, 1647, 1660].contains(finding.rule.id) else {
                return finding
            }
            let path = finding.rule.id == 1623 ? [0] : [0, 0]
            return InheritedInvariantFinding(rule: finding.rule, occurrenceIndices: path, passed: true)
        }
        for (structure, invariants) in [
            (shape.findings, omitted), (shape.findings, duplicated),
            (shape.findings, displaced), (movedSelection, movedAssembler)
        ] {
            let altered = replacingFindings(in: shape, structure: structure, invariants: invariants)
            #expect(descriptor.verifiedReferences(in: altered, identity: shape.identity).isEmpty)
        }
    }

    @Test
    func rejectsTruncatedAggregateWhenAssemblerIsFirst() throws {
        var root = try #require(LosslessJSONValue(parsing: Self.original).object)
        root["agent"] = .array(Array(try #require(root["agent"]?.array).reversed()))
        let shape = try agentShape(in: root)
        let descriptor = try #require(GeneratedProfileValidation.activeConversionAgentShapes[shape.identity])
        #expect(descriptor.verifiedReferences(in: shape, identity: shape.identity).count == 6)
        let structure = shape.findings.map { finding in
            guard [1582, 1583, 1606].contains(finding.rule.id) else {
                return finding
            }
            return StructuralProfileEvidence.Finding(
                rule: finding.rule,
                passed: true,
                occurrenceCount: 1,
                parentIndices: [],
                failedOccurrenceIndices: [],
                selectedOccurrenceIndices: [0]
            )
        }
        let invariants = shape.invariantFindings.filter {
            ![1577, 1602, 1613].contains($0.rule.id) || $0.occurrenceIndices.first == 0
        }
        let altered = replacingFindings(in: shape, structure: structure, invariants: invariants)
        #expect(descriptor.verifiedReferences(in: altered, identity: shape.identity).isEmpty)
    }

    private func replacingFindings(
        in shape: StructuralProfileEvidence,
        structure: [StructuralProfileEvidence.Finding],
        invariants: [InheritedInvariantFinding]
    ) -> StructuralProfileEvidence {
        .init(
            identity: shape.identity,
            inventorySHA256: shape.inventorySHA256,
            findings: structure,
            invariantFindings: invariants,
            unresolvedRuleIDs: shape.unresolvedRuleIDs,
            notApplicableRuleIDs: shape.notApplicableRuleIDs,
            effectiveRuleCount: shape.effectiveRuleCount,
            unmappedRuleCount: shape.unmappedRuleCount,
            unresolvedReferenceCount: shape.unresolvedReferenceCount,
            requiredImposedProfiles: shape.requiredImposedProfiles,
            unresolvedProfileReferenceIDs: shape.unresolvedProfileReferenceIDs
        )
    }

    @Test
    func withholdsAgentShapeForIncompleteOrAmbiguousSource() throws {
        let root = try #require(LosslessJSONValue(parsing: Self.original).object)
        let agents = try #require(root["agent"]?.array)
        let other = try #require(agents[0].object)
        let assembler = try #require(agents[1].object)
        let unseen = assembler.merging(["futureMember": .string("unknown")]) { first, _ in first }
        let malformed = assembler.merging(["who": .array([])]) { _, last in last }
        let unclassifiable = assembler.merging(["_type": .object(["id": .string("metadata")])]) { first, _ in first }
        let fragmentWho: LosslessJSONValue = .object(["reference": .string("#missing")])
        let otherFragment = other.merging(["who": fragmentWho]) { _, last in last }
        let assemblerFragment = assembler.merging(["who": fragmentWho]) { _, last in last }
        let combiningFragment: LosslessJSONValue = .object(["reference": .string("#\u{0301}missing")])
        let combiningAssembler = assembler.merging(["who": combiningFragment]) { _, last in last }
        let shadowWho: LosslessJSONValue = .object([
            "reference": .string("Device/example"),
            "_reference": .object(["id": .string("metadata")])
        ])
        let shadow = assembler.merging(["who": shadowWho]) { _, last in last }
        let cases: [LosslessJSONValue?] = [
            nil, .null, .object(assembler), .array([agents[1], agents[1]]), .array([agents[0]]),
            .array([.object(unseen)]), .array([.object(malformed)]), .array([agents[1], .object(unclassifiable)]),
            .array([.object(otherFragment), agents[1]]), .array([agents[0], .object(assemblerFragment)]),
            .array([agents[0], .object(shadow)]), .array([agents[0], .object(combiningAssembler)])
        ]
        for written in cases {
            var altered = root
            altered["agent"] = written
            let shape = try agentShape(in: altered)
            #expect(Self.shapeRules.isDisjoint(with: shape.findings.map(\.rule.id) + shape.invariantFindings.map(\.rule.id)))
        }
    }

    @Test
    func timeTypesRequireOriginalReferencesAndExcludePeriod() throws {
        var root = try #require(LosslessJSONValue(parsing: Self.original).object)
        root["recorded"] = .string("2026-08-17T23:30:00Z")
        let base = try agentShape(in: root)
        let time = try #require(GeneratedProfileValidation.activeConversionTimeReferences[base.identity])
        let types = try #require(time.types)
        let proof = try #require(time.classify(root, structure: base).proof)
        let evidence = recordVersionEvidence(["resource": .object(root)], root: root)
        let profile = try #require(evidence.profile)
        let structure = try #require(evidence.structure)
        let bindings = try #require(evidence.requiredBindings)
        let coverage = try #require(evidence.activeCoverage)
        #expect(Set([1546, 1552]).isSubset(of: coverage.verifiedRuleIDs))
        #expect(time.accepts(proof, profile: profile, structure: structure, bindings: bindings))
        #expect(!time.accepts(nil, profile: profile, structure: structure, bindings: bindings))
        for missing in [time.recorded, time.occurredDateTime] {
            let altered = BundleRuleEvidence.Profile(
                identity: profile.identity,
                effectiveRuleCount: profile.effectiveRuleCount,
                effectiveReferenceCount: profile.effectiveReferenceCount,
                findings: profile.findings,
                inapplicableReferences: profile.inapplicableReferences.filter { missing != time.occurredDateTime || $0 != time.occurredPeriod },
                verifiedReferences: profile.verifiedReferences.filter { $0 != missing }
            )
            #expect(!time.accepts(proof, profile: altered, structure: structure, bindings: bindings))
        }

        root.removeValue(forKey: "occurredDateTime")
        root["occurredPeriod"] = .object(["start": .string("2026-08-17T23:30:00Z")])
        let period = recordVersionEvidence(["resource": .object(root)], root: root)
        let findings = try #require(period.structure).findings.filter { [1546, 1552].contains($0.rule.id) }
        #expect(findings == [types.recorded])
        #expect(period.profile?.inapplicableReferences.contains(time.occurredPeriod) == false)
    }

    @Test
    func rootAgentBindingsKeepTheAssemblerIndexAndLeaveUnknownSiblingsOpen() throws {
        let root = try logicalSourceRoot()
        let agents = try #require(root["agent"]?.array)
        let typed = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(root).canonicalBytes())
        let (structure, bindings) = try rootAgentInputs(root)
        let plan = try #require(GeneratedProfileValidation.activeConversionRootAgentBindings[structure.identity])
        let proof = try #require(plan.prove(in: root, typed: typed, structure: structure, bindings: bindings))
        #expect(proof.references.map(\.id) == [372, 393])
        #expect(Array(proof.adding(to: structure).findings.suffix(2)) == [
            plan.aggregate.finding(at: [0, 1]), plan.slice.finding(at: [1])
        ])

        let author = try #require(agents[0].object)
        let foreign: LosslessJSONValue = .object([
            "coding": .array([.object(["system": .string("https://example.org/roles"), "code": .string("unknown")])])
        ])
        var changed = root
        changed["agent"] = .array([.object(author.merging(["type": foreign]) { _, new in new }), agents[1]])
        let changedTyped = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(changed).canonicalBytes())
        let (changedStructure, changedBindings) = try rootAgentInputs(changed)
        let slice = try #require(plan.prove(in: changed, typed: changedTyped, structure: changedStructure, bindings: changedBindings))
        #expect(slice.references.map(\.id) == [393])
        #expect(slice.adding(to: changedStructure).findings.last == plan.slice.finding(at: [1]))
    }

    @Test
    func rootAgentBindingsRefuseMismatchedOrDecoratedAssembler() throws {
        let root = try logicalSourceRoot()
        let agents = try #require(root["agent"]?.array)
        let assembler = try #require(agents[1].object)
        let coding = try #require(assembler["type"]?.object?["coding"]?.array?.first?.object)
        let typed = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(root).canonicalBytes())
        let (structure, bindings) = try rootAgentInputs(root)
        let plan = try #require(GeneratedProfileValidation.activeConversionRootAgentBindings[structure.identity])
        var swapped = root
        swapped["agent"] = .array([agents[1], agents[0]])
        let swappedTyped = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(swapped).canonicalBytes())
        #expect(plan.prove(in: root, typed: swappedTyped, structure: structure, bindings: bindings) == nil)
        var versioned = root
        versioned["meta"] = .object(["profile": .array([.string(structure.identity[1] + "|0.10.0")])])
        let versionedTyped = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(versioned).canonicalBytes())
        #expect(plan.prove(in: root, typed: versionedTyped, structure: structure, bindings: bindings) == nil)

        let alterations: [[String: LosslessJSONValue]] = [
            ["version": .string("unknown")],
            ["_code": .object(["id": .string("shadow")])],
            ["code": .string("author")]
        ]
        for alteration in alterations {
            let alteredCoding = coding.merging(alteration) { _, new in new }
            var changed = root
            let type: LosslessJSONValue = .object(["coding": .array([.object(alteredCoding)])])
            changed["agent"] = .array([agents[0], .object(assembler.merging(["type": type]) { _, new in new })])
            let (changedStructure, changedBindings) = try rootAgentInputs(changed)
            #expect(plan.prove(in: changed, typed: typed, structure: changedStructure, bindings: changedBindings) == nil)
        }
    }

    private func rootAgentInputs(_ root: [String: LosslessJSONValue]) throws -> (StructuralProfileEvidence, RequiredBindingProfileEvidence) {
        let structure = try agentShape(in: root)
        let bindings = try #require(RequiredBindingEvaluator.evaluate(.object(root), profileIdentity: structure.identity))
        return (structure, bindings)
    }

    @Test
    func activityRequiresTheExactWrittenCodingAndCheckedLifecycle() throws {
        var root = try logicalSourceRoot()
        let activity = GeneratedProvenanceValidation.activity
        let coding: [String: LosslessJSONValue] = [
            "system": .string(activity.system), "code": .string(activity.code), "display": .string(activity.display)
        ]
        root["activity"] = .object(["coding": .array([.object(coding)])])
        let typed = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(root).canonicalBytes())
        let base = try baseStructure(root)
        let proof = try #require(ConversionProvenanceValidation.activityProof(in: root, typed: typed, structure: base))
        #expect(proof.matches(proof.adding(to: base)))
        #expect(proof.references.map(\.id) == [359])

        let wrong = coding.merging(["code": .string("create")]) { _, new in new }
        let shadow: LosslessJSONValue = .object(["id": .string("shadow")])
        let decorated = coding.merging(["_code": shadow]) { _, new in new }
        let missingDisplay = coding.filter { $0.key != "display" }
        for codings in [[coding, wrong], [wrong], [decorated], [missingDisplay]] {
            let altered = root.merging(["activity": .object(["coding": .array(codings.map(LosslessJSONValue.object))])]) { _, new in new }
            #expect(ConversionProvenanceValidation.activityProof(in: altered, typed: typed, structure: base) == nil)
        }
        let shadowed = root.merging(["_activity": shadow]) { _, new in new }
        #expect(ConversionProvenanceValidation.activityProof(in: shadowed, typed: typed, structure: base) == nil)

        let changed = root.merging(["activity": .object(["coding": .array([.object(wrong)])])]) { _, new in new }
        let otherTyped = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(changed).canonicalBytes())
        #expect(ConversionProvenanceValidation.activityProof(in: root, typed: otherTyped, structure: base) == nil)

        for claim in [
            base.identity[1] + "|0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-conversion-provenance"
        ] {
            let altered = root.merging(["meta": .object(["profile": .array([.string(claim)])])]) { _, new in new }
            let other = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(altered).canonicalBytes())
            #expect(ConversionProvenanceValidation.activityProof(in: altered, typed: typed, structure: base) == nil)
            #expect(ConversionProvenanceValidation.activityProof(in: root, typed: other, structure: base) == nil)
            if !claim.contains("|") {
                let foreign = try baseStructure(altered)
                #expect(ConversionProvenanceValidation.activityProof(in: altered, typed: other, structure: foreign) == nil)
            }
        }
    }

    @Test
    func logicalSourceRequiresTheOriginalClosedOccurrence() throws {
        let root = try logicalSourceRoot()
        let typed = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(root).canonicalBytes())
        let base = try baseStructure(root)
        let proof = try #require(ConversionProvenanceValidation.LogicalSource.prove(root, typed: typed, structure: base))
        #expect(proof.matches(proof.adding(to: base)))

        let entity = try #require(root["entity"]?.array?.first?.object)
        let what = try #require(entity["what"]?.object)
        let identifier = try #require(what["identifier"]?.object)
        let shadow: LosslessJSONValue = .object(["id": .string("shadow")])
        let wrongCoding: LosslessJSONValue = .object([
            "code": .string("record-version"),
            "system": .string(GeneratedProvenanceValidation.sourceRecord.system)
        ])
        let badIdentifiers: [[String: LosslessJSONValue]] = [
            ["system": .string("https://bad host/foo")],
            ["system": .string("https://example.org/other")],
            ["value": .string("v0:key:0:" + String(repeating: "a", count: 43))],
            ["value": .string("v0:key:1:b" + String(repeating: "a", count: 42))],
            ["_value": shadow],
            ["type": .object(["coding": .array([.object(["code": .string("source-record")])])])],
            ["type": .object(["coding": .array([wrongCoding])])]
        ]
        let malformed = badIdentifiers.map { changes in
            ["what": LosslessJSONValue.object(["identifier": .object(identifier.merging(changes) { _, new in new })])]
        }
        let entityChanges: [[String: LosslessJSONValue]] = malformed + [
            ["role": .string("revision")],
            ["_role": shadow],
            ["_what": shadow],
            ["unknown": shadow],
            ["modifierExtension": .array([shadow])],
            ["what": .object(what.merging(["reference": .string("Observation/example")]) { _, new in new })],
            ["what": .object(what.merging(["_reference": shadow]) { _, new in new })],
            ["what": .object(what.merging(["_identifier": shadow]) { _, new in new })]
        ]
        for changes in entityChanges {
            var altered = root
            altered["entity"] = .array([.object(entity.merging(changes) { _, new in new })])
            #expect(ConversionProvenanceValidation.LogicalSource.prove(altered, typed: typed, structure: base) == nil)
        }

        var changedRole = root
        changedRole["entity"] = .array([.object(entity.merging(["role": .string("revision")]) { _, new in new })])
        let otherTyped = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(changedRole).canonicalBytes())
        #expect(ConversionProvenanceValidation.LogicalSource.prove(root, typed: otherTyped, structure: base) == nil)

        var dislocated = root
        dislocated["entity"] = .array([.object(["role": .string("revision")]), .object(entity)])
        #expect(ConversionProvenanceValidation.LogicalSource.prove(dislocated, typed: typed, structure: base) == nil)
        for member in ["_entity", "implicitRules", "modifierExtension", "unknown"] {
            var altered = root
            altered[member] = shadow
            #expect(ConversionProvenanceValidation.LogicalSource.prove(altered, typed: typed, structure: base) == nil)
        }

        let author = GeneratedProvenanceValidation.author
        let sourceAgent: [String: LosslessJSONValue] = [
            "type": .object(["coding": .array([.object(["system": .string(author.system), "code": .string(author.code)])])]),
            "who": .object(["reference": .string("Device/example")])
        ]
        func rootWithAgents(_ agents: [LosslessJSONValue]) -> [String: LosslessJSONValue] {
            var updated = root
            var sourced = entity
            sourced["agent"] = .array(agents)
            updated["entity"] = .array([.object(sourced)])
            return updated
        }
        let withAuthor = rootWithAgents([.object(sourceAgent)])
        let typedAuthor = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(withAuthor).canonicalBytes())
        #expect(ConversionProvenanceValidation.LogicalSource.prove(withAuthor, typed: typedAuthor, structure: base) != nil)
        #expect(ConversionProvenanceValidation.LogicalSource.prove(withAuthor, typed: typed, structure: base) == nil)
        #expect(ConversionProvenanceValidation.LogicalSource.prove(root, typed: typedAuthor, structure: base) == nil)

        let alternatives: [[LosslessJSONValue]] = [
            [.object(sourceAgent), .object(sourceAgent)],
            [.object(sourceAgent.merging(["type": .object(["coding": .array([wrongCoding])])]) { _, new in new })],
            [.object(sourceAgent.merging(["_who": shadow]) { _, new in new })],
            [.object(sourceAgent.merging(["who": .object(["reference": .string("Device/other")])]) { _, new in new })]
        ]
        for agents in alternatives {
            #expect(ConversionProvenanceValidation.LogicalSource.prove(
                rootWithAgents(agents), typed: typedAuthor, structure: base
            ) == nil)
        }
    }

    @Test
    func logicalSourceReconciliationRequiresTheExactLinkedRoster() throws {
        let root = try logicalSourceRoot()
        let typed = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(root).canonicalBytes())
        let base = try baseStructure(root)
        let plan = try #require(GeneratedProfileValidation.activeConversionLogicalSources[base.identity])
        let foreign = try #require(GeneratedProfileValidation.activeConversionLogicalSources.first { $0.key != base.identity }?.value)
        let proof = try #require(ConversionProvenanceValidation.LogicalSource.prove(root, typed: typed, structure: base))
        let cohort = proof.adding(to: base)
        for row in [try #require(plan.prerequisites.first), try #require(plan.findings.first)] {
            let missing = cohort.findings.filter { $0.rule.id != row.rule.id }
            #expect(!proof.matches(replacingFindings(in: cohort, structure: missing, invariants: cohort.invariantFindings)))
            let foreignRow = try #require((foreign.prerequisites + foreign.findings).first { $0.rule.id == row.rule.id })
            let spliced = missing + [foreignRow]
            #expect(!proof.matches(replacingFindings(in: cohort, structure: spliced, invariants: cohort.invariantFindings)))
            let forged = StructuralProfileEvidence.Finding(
                rule: row.rule,
                passed: true,
                occurrenceCount: row.occurrenceCount,
                parentIndices: row.parentIndices + [1],
                failedOccurrenceIndices: []
            )
            #expect(!proof.matches(replacingFindings(in: cohort, structure: missing + [forged], invariants: cohort.invariantFindings)))
        }

        let inspected = BundleRuleEvidence.Recorder.provenance(
            index: 0,
            context: (.object(["resource": .object(root)]), true),
            root: root,
            result: .init(errors: [], unresolved: []),
            targetProofs: nil,
            typed: typed
        )
        let profile = try #require(inspected.profile)
        let structure = try #require(inspected.structure)
        let bindings = try #require(inspected.requiredBindings)
        #expect(inspected.activeCoverage != nil)
        let shortened = ConversionProvenanceValidation.OccurrencePlan(
            prerequisites: [],
            invariantPrerequisites: plan.invariantPrerequisites,
            findings: plan.findings,
            references: plan.references
        )
        #expect(plan.accepts(proof, profile: profile, structure: structure, bindings: bindings))
        #expect(!shortened.accepts(proof, profile: profile, structure: structure, bindings: bindings))
        let entryWithUnknownContent: LosslessJSONValue = .object(["resource": .object(root), "unknown": .boolean(true)])
        let unknown = BundleRuleEvidence.Recorder.provenance(
            index: 0,
            context: (entryWithUnknownContent, true),
            root: root,
            result: .init(errors: [], unresolved: []),
            targetProofs: nil,
            typed: typed
        )
        #expect(plan.ruleIDs.isDisjoint(with: unknown.structure?.findings.map(\.rule.id) ?? []))
        #expect(unknown.profile?.verifiedReferences.allSatisfy { !plan.references.contains($0) } == true)
        let time = try #require(GeneratedProfileValidation.activeConversionTimeReferences[base.identity])
        let timeProof = try #require(time.classify(root, structure: base).proof)
        let agent = try #require(GeneratedProfileValidation.activeConversionRootAgentBindings[base.identity])
        let shape = try agentShape(in: root)
        let agentProof = try #require(agent.prove(in: root, typed: typed, structure: shape, bindings: bindings))
        var proofs = BundleRuleEvidence.ActiveConversionProofs(rootAgent: agentProof, time: timeProof)
        #expect(BundleRuleEvidence.reconcileActiveProvenance(
            profile: profile, structure: structure, bindings: bindings, proofs: proofs
        ) == nil)
        proofs.source = proof
        #expect(BundleRuleEvidence.reconcileActiveProvenance(
            profile: profile, structure: structure, bindings: bindings, proofs: proofs
        ) != nil)
        let conflictingPrerequisite = try #require(plan.prerequisites.first).rule.id
        let conflictingBindings = RequiredBindingProfileEvidence(
            identity: bindings.identity,
            inventorySHA256: bindings.inventorySHA256,
            findings: bindings.findings,
            unresolvedRuleIDs: bindings.unresolvedRuleIDs + [conflictingPrerequisite],
            notApplicableRuleIDs: bindings.notApplicableRuleIDs,
            choiceApplicability: bindings.choiceApplicability
        )
        #expect(BundleRuleEvidence.reconcileActiveProvenance(
            profile: profile, structure: structure, bindings: conflictingBindings, proofs: proofs
        ) == nil)
        let previous = profile.verifiedReferences.filter { reference in
            !plan.references.contains(reference)
        }
        let roster = Array(plan.references.dropLast())
        let foreignEdge = try #require(foreign.references.last)
        for references in [previous + roster, previous + roster + [foreignEdge], previous + roster + [roster[0]]] {
            let altered = BundleRuleEvidence.Profile(
                identity: profile.identity,
                effectiveRuleCount: profile.effectiveRuleCount,
                effectiveReferenceCount: profile.effectiveReferenceCount,
                findings: profile.findings,
                inapplicableReferences: profile.inapplicableReferences,
                verifiedReferences: references
            )
            #expect(BundleRuleEvidence.reconcileActiveProvenance(
                profile: altered, structure: structure, bindings: bindings, proofs: proofs
            ) == nil)
        }
    }

    @Test
    func recordVersionRequiresTheOriginalExtensionAndEntryKey() throws {
        let entry = try recordVersionEntry()
        let root = try #require(entry["resource"]?.object)
        let version = try #require(root["extension"]?.array?.first?.object)
        let identifier = try #require(version["valueIdentifier"]?.object)
        let coding = try #require(identifier["type"]?.object?["coding"]?.array?.first)
        let shadow: LosslessJSONValue = .object(["id": .string("shadow")])
        let good = recordVersionEvidence(entry, root: root)
        #expect(good.activeCoverage?.verifiedRuleIDs.contains(1518) == true)
        #expect(good.profile?.verifiedReferences.map(\.id).filter { [453, 454].contains($0) } == [453, 454])
        let profile = try #require(good.profile)
        let plan = try #require(GeneratedProfileValidation.activeConversionRecordVersions[profile.identity])
        #expect(good.recordVersionIdentifierCopy == plan.identifierCopy)
        let copy = try #require(good.recordVersionIdentifierCopy)
        #expect(copy.extensionIdentity[1] == GeneratedProvenanceValidation.recordVersionURL)
        #expect(copy.bindingReference.canonical == "http://hl7.org/fhir/ValueSet/identifier-type|4.0.1")
        #expect(copy.containingProfileReference.canonical == GeneratedProvenanceValidation.recordVersionURL)
        #expect(good.activeCoverage?.unresolvedReferenceIDs.contains(copy.containingProfileReference.id) == true)
        #expect(good.activeCoverage?.unresolvedRuleIDs.contains(copy.containingTypeRule.id) == true)

        let changedID = identifier.merging(["value": .string("v0:key:2:" + String(repeating: "a", count: 43))]) { _, new in new }
        let alteredExtensions: [[LosslessJSONValue]] = [
            [.object(version.merging(["url": .string("https://example.org/version")]) { _, new in new })],
            [.object(version), .object(version)],
            [.object(["url": .string("https://example.org/sibling"), "valueBoolean": .boolean(true)]), .object(version)],
            [.object(version.merging(["valueIdentifier": .object(changedID)]) { _, new in new })],
            [.object(version.merging(["_url": shadow]) { _, new in new })],
            [.object(version.merging(["_valueIdentifier": shadow]) { _, new in new })],
            [.object(version.merging(["valueIdentifier": .object(identifier.merging(["_value": shadow]) { _, new in new })]) { _, new in new })],
            [.object(version.merging(["extension": .array([shadow])]) { _, new in new })],
            [.object(version.merging(["valueString": .string("other choice")]) { _, new in new })],
            [.object(version.merging(["modifierExtension": .array([shadow])]) { _, new in new })]
        ]
        for extensions in alteredExtensions {
            let changed = root.merging(["extension": .array(extensions)]) { _, new in new }
            let changedEntry = entry.merging(["resource": .object(changed)]) { _, new in new }
            expectNoRecordVersion(recordVersionEvidence(changedEntry, root: changed))
        }
        let modifiedEntry = entry.merging(["modifierExtension": .array([shadow])]) { _, new in new }
        expectNoRecordVersion(recordVersionEvidence(modifiedEntry, root: root))
        let modifiedRoot = root.merging(["_implicitRules": shadow]) { _, new in new }
        expectNoRecordVersion(recordVersionEvidence(
            entry.merging(["resource": .object(modifiedRoot)]) { _, new in new }, root: modifiedRoot
        ))
        expectNoRecordVersion(recordVersionEvidence(entry, root: root, knownEnvelope: false))
        let mismatchedRoot = root.merging(["_extension": shadow]) { _, new in new }
        expectNoRecordVersion(recordVersionEvidence(entry, root: mismatchedRoot))
        let wrongKey = LosslessJSONValue.array([
            .object(["url": .string(BundleWrittenEntryChecks.entryKeyURL), "valueIdentifier": .object(changedID)])
        ])
        expectNoRecordVersion(recordVersionEvidence(entry.merging(["extension": wrongKey]) { _, new in new }, root: root))

        // Even identical copies cannot prove the closed shape when both carry an extra coding.
        let translated = identifier.merging(["type": .object(["coding": .array([coding, coding])])]) { _, new in new }
        let translatedExtensions: LosslessJSONValue = .array([
            .object(version.merging(["valueIdentifier": .object(translated)]) { _, new in new })
        ])
        let translatedRoot = root.merging(["extension": translatedExtensions]) { _, new in new }
        let translatedEntry = entry.merging([
            "resource": .object(translatedRoot),
            "extension": .array([
                .object(["url": .string(BundleWrittenEntryChecks.entryKeyURL), "valueIdentifier": .object(translated)])
            ])
        ]) { _, new in new }
        expectNoRecordVersion(recordVersionEvidence(translatedEntry, root: translatedRoot))
    }

    @Test
    func recordVersionRejectsSplicedPrerequisitesAndConflictingDispositions() throws {
        let entry = try recordVersionEntry()
        let root = try #require(entry["resource"]?.object)
        let base = try agentShape(in: root)
        let time = try #require(GeneratedProfileValidation.activeConversionTimeReferences[base.identity])
        let timeProof = try #require(time.classify(root, structure: base).proof)
        let proof = try #require(ConversionProvenanceValidation.RecordVersionExtension.prove(in: entry, structure: base))
        let plan = try #require(GeneratedProfileValidation.activeConversionRecordVersions[base.identity])
        let foreign = try #require(GeneratedProfileValidation.activeConversionRecordVersions.first { $0.key != base.identity }?.value)
        let original = try #require(plan.prerequisites.first)
        let borrowed = try #require(foreign.prerequisites.first)
        let missing = base.findings.filter { $0.rule.id != original.rule.id }
        for rows in [missing, missing + [borrowed], base.findings + [original]] {
            let altered = replacingFindings(in: base, structure: rows, invariants: base.invariantFindings)
            #expect(ConversionProvenanceValidation.RecordVersionExtension.prove(in: entry, structure: altered) == nil)
        }

        let invariant = try #require(plan.invariantPrerequisites.first)
        let foreignInvariant = try #require(foreign.invariantPrerequisites.first)
        let rest = base.invariantFindings.filter { $0.rule.id != invariant.rule.id }
        for rows in [rest, rest + [foreignInvariant], base.invariantFindings + [invariant]] {
            let altered = replacingFindings(in: base, structure: base.findings, invariants: rows)
            #expect(ConversionProvenanceValidation.RecordVersionExtension.prove(in: entry, structure: altered) == nil)
        }

        let evidence = recordVersionEvidence(entry, root: root)
        let profile = try #require(evidence.profile)
        let structure = try #require(evidence.structure)
        let bindings = try #require(evidence.requiredBindings)
        let shortened = ConversionProvenanceValidation.OccurrencePlan(
            prerequisites: plan.prerequisites,
            invariantPrerequisites: [],
            findings: plan.findings,
            references: plan.references
        )
        #expect(plan.accepts(proof, profile: profile, structure: structure, bindings: bindings))
        #expect(!shortened.accepts(proof, profile: profile, structure: structure, bindings: bindings))
        #expect(BundleRuleEvidence.reconcileActiveProvenance(
            profile: profile, structure: structure, bindings: bindings, proofs: .init(version: proof, time: timeProof)
        ) != nil)
        #expect(BundleRuleEvidence.reconcileActiveProvenance(
            profile: profile, structure: structure, bindings: bindings, proofs: .init(time: timeProof)
        ) == nil)
        let conflicting = RequiredBindingProfileEvidence(
            identity: bindings.identity,
            inventorySHA256: bindings.inventorySHA256,
            findings: bindings.findings,
            unresolvedRuleIDs: bindings.unresolvedRuleIDs,
            notApplicableRuleIDs: bindings.notApplicableRuleIDs + [original.rule.id],
            choiceApplicability: bindings.choiceApplicability
        )
        #expect(BundleRuleEvidence.reconcileActiveProvenance(
            profile: profile, structure: structure, bindings: conflicting, proofs: .init(version: proof, time: timeProof)
        ) == nil)
        let altered = BundleRuleEvidence.Profile(
            identity: profile.identity,
            effectiveRuleCount: profile.effectiveRuleCount,
            effectiveReferenceCount: profile.effectiveReferenceCount,
            findings: profile.findings,
            inapplicableReferences: profile.inapplicableReferences,
            verifiedReferences: profile.verifiedReferences.filter { $0.id != 454 }
        )
        #expect(BundleRuleEvidence.reconcileActiveProvenance(
            profile: altered, structure: structure, bindings: bindings, proofs: .init(version: proof, time: timeProof)
        ) == nil)
    }

    private func recordVersionEntry() throws -> [String: LosslessJSONValue] {
        var root = try #require(LosslessJSONValue(parsing: Self.original).object)
        var version = try #require(root["extension"]?.array?.first?.object)
        var identifier = try #require(version["valueIdentifier"]?.object)
        identifier["value"] = .string("v0:key:1:" + String(repeating: "a", count: 43))
        version["valueIdentifier"] = .object(identifier)
        root["extension"] = .array([.object(version)])
        return [
            "resource": .object(root),
            "fullUrl": .string("urn:uuid:6ebccd5b-7e54-5cf7-834c-073cec12ac8d"),
            "extension": .array([
                .object(["url": .string(BundleWrittenEntryChecks.entryKeyURL), "valueIdentifier": .object(identifier)])
            ])
        ]
    }

    private func recordVersionEvidence(
        _ entry: [String: LosslessJSONValue], root: [String: LosslessJSONValue], knownEnvelope: Bool = true
    ) -> BundleRuleEvidence.ProvenanceEvidence {
        BundleRuleEvidence.Recorder.provenance(
            index: 0, context: (.object(entry), knownEnvelope), root: root, result: .init(errors: [], unresolved: []), targetProofs: nil
        )
    }

    private func expectNoRecordVersion(_ evidence: BundleRuleEvidence.ProvenanceEvidence) {
        #expect(evidence.recordVersionIdentifierCopy == nil)
        #expect(evidence.structure?.findings.contains { [1518, 1519].contains($0.rule.id) } != true)
        #expect(evidence.profile?.verifiedReferences.contains { [453, 454].contains($0.id) } != true)
    }

    private func logicalSourceRoot() throws -> [String: LosslessJSONValue] {
        var root = try #require(LosslessJSONValue(parsing: Self.original).object)
        root["target"] = .array([.object(["reference": .string("Observation/example")])])
        root["recorded"] = .string("2026-08-17T23:30:00Z")
        let coding: LosslessJSONValue = .object([
            "code": .string("source-record"),
            "system": .string(GeneratedProvenanceValidation.sourceRecord.system)
        ])
        let identifier: LosslessJSONValue = .object([
            "system": .string("https://example.org/source-record"),
            "value": .string("v0:key:1:" + String(repeating: "a", count: 43)),
            "type": .object(["coding": .array([coding])])
        ])
        let entity: LosslessJSONValue = .object(["role": .string("source"), "what": .object(["identifier": identifier])])
        root["entity"] = .array([entity])
        return root
    }

    private func agentShape(in root: [String: LosslessJSONValue]) throws -> StructuralProfileEvidence {
        let base = try baseStructure(root)
        return ConversionProvenanceValidation.addPopulatedBounds(in: root, to: base)
    }

    private func findings(in root: [String: LosslessJSONValue]) throws -> [StructuralProfileEvidence.Finding] {
        let base = try baseStructure(root)
        let populated = ConversionProvenanceValidation.addPopulatedBounds(in: root, to: base)
        #expect(populated.findings.starts(with: base.findings))
        #expect(populated.notApplicableRuleIDs == base.notApplicableRuleIDs)
        #expect(populated.unresolvedRuleIDs == base.unresolvedRuleIDs)
        return populated.findings.dropFirst(base.findings.count).filter { Self.rules.contains($0.rule.id) }
    }

    private func baseStructure(_ root: [String: LosslessJSONValue]) throws -> StructuralProfileEvidence {
        let claim = try #require(BundleRuleEvidence.Recorder.singleClaim(root))
        let selected = try #require(BundleRuleAttributionCatalog.profile(canonical: claim))
        return try #require(StructuralRuleEvaluator.evaluate(.object(root), profileIdentity: selected.identity))
    }
}
