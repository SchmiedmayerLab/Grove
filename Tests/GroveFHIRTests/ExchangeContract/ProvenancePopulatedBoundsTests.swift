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
        #expect(Set([372, 375, 376, 377, 378, 379, 380, 393, 396]).isSubset(of: coverage.unresolvedReferenceIDs))
        #expect(Set([1617, 1665]).isSubset(of: coverage.unresolvedRuleIDs))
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
