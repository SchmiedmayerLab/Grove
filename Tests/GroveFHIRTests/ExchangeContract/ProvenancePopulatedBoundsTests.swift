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
        let inputSHA256: String
        let ruleFingerprint: String
    }

    private static let rules: Set<Int> = [1516, 1517, 1524, 1525, 1543, 1544, 1615, 1616, 1649, 1650, 1662, 1663]
    private static let whoRules: Set<Int> = [1615, 1616, 1662, 1663]
    private static let assemblerRules: Set<Int> = [1649, 1650, 1662, 1663]
    private static let corpus = ProcessInfo.processInfo.environment["GROVE_PROVENANCE_POPULATED_BOUNDS_DIR"]

    private static let fixtures: [Fixture] = [
        .init(
            filename: "healthkit-retained.json",
            inputSHA256: "f394fba24dcb14c40112ccbeeb049bc83d9f667a5e076ad7395e155ccb15b854",
            ruleFingerprint: "30751368e65802d89c20337b152fecd032ea857fcc7ff6dfef66703cdc5dd046"
        ),
        .init(
            filename: "withings-serving-heart-rate.json",
            inputSHA256: "db49626c2f503b65a3202417808a15dc28a2f68a8bdd367c6589a31811e2a463",
            ruleFingerprint: "9b276e9920c8dd12996e08db993c7444324174d208c385c85b1bd89d70b8e934"
        ),
        .init(
            filename: "withings-serving-blood-pressure.json",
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
        let provenance = try #require(evidence.provenances.first)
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
        #expect(!coverage.unresolvedReferenceIDs.isEmpty)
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
