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

struct BundleRuleEvidenceTests {
    private typealias Fixtures = ExchangeRecordFixtures

    private static let absentEntryBranchRules = [
        16892, 16893, 16894, 16895, 16896, 16898, 16899, 16900, 16901, 16902, 16905, 16906,
        16907, 16908, 16909, 16911, 16912, 16913, 16914, 16916, 16917, 16918, 16926, 16927,
        16928, 16929, 16930, 16932, 16933, 16934, 16935, 16936, 16939, 16940, 16941, 16942,
        16943, 16945, 16946, 16947, 16948, 16950, 16951, 16952, 16953, 16955, 16956, 16957,
        16958, 16960, 16961, 16962, 16963, 16965, 16966, 16967, 16968, 16970, 16971, 16972,
        16980, 16981, 16982, 16983, 16984, 16986, 16987, 16988, 16989, 16990, 16993, 16994,
        16995, 16996, 16998, 16999, 17000, 17001, 17003, 17004, 17005, 17006, 17008, 17009,
        17010, 17011, 17013, 17014, 17015, 17017, 17018, 17019
    ]

    private func record() throws -> ExchangeRecord {
        let assembler = try Fixtures.assembler()
        var draft = try Fixtures.draft(assembler: assembler)
        guard case .observation(var observation) = draft.outputs[0].resource else {
            throw ExchangeAssemblyError.noOutputs
        }
        observation.category = [
            CodeableConcept(coding: [Coding(code: "vital-signs", system: "http://terminology.hl7.org/CodeSystem/observation-category")])
        ]
        draft.outputs[0].resource = .observation(observation)
        return try assembler.assemble(draft).record
    }

    private func mutate(_ bytes: Data, _ transform: (inout [String: Any]) throws -> Void) throws -> Data {
        var root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        try transform(&root)
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private func mutateLaterEntryKey(
        _ bytes: Data, transform: (inout [String: Any]) throws -> Void
    ) throws -> Data {
        try mutate(bytes) { root in
            var entries = try #require(root["entry"] as? [[String: Any]])
            try #require(entries.indices.contains(1))
            var extensions = try #require(entries[1]["extension"] as? [[String: Any]])
            let index = try #require(extensions.firstIndex {
                $0["url"] as? String == Canonicals.entryKey.value?.url.absoluteString
            })
            var selected = extensions.remove(at: index)
            try transform(&selected)
            extensions.insert(selected, at: 0)
            extensions.insert(["url": "https://example.org/ordinary", "valueString": "synthetic"], at: 0)
            entries[1]["extension"] = extensions
            root["entry"] = entries
        }
    }

    @Test(arguments: [ExchangeGraph.Kind.active, .retraction], [false, true])
    func entryKeyFaultsRetainWrittenDiagnostic(kind: ExchangeGraph.Kind, numericValue: Bool) throws {
        let original = try kind == .active ? record() : Fixtures.retraction()
        #expect(WearableProfileValidator.validate(graphJSON: original.json, kind: kind).outcome == .indeterminate)
        let altered = try mutateLaterEntryKey(original.json) { key in
            if numericValue {
                var identifier = try #require(key["valueIdentifier"] as? [String: Any])
                identifier["value"] = 123
                key["valueIdentifier"] = identifier
                key["_url"] = ["id": "primitive-id"]
            } else {
                key["extension"] = [["url": "nested-test", "valueString": "synthetic"]]
            }
        }
        let location = "Bundle.entry[1].extension[1]" + (numericValue ? ".valueIdentifier.value" : "")
        let code = numericValue ? "profile.generated-structural" : "ext-1"
        let result = WearableProfileValidator.validate(graphJSON: altered, kind: kind)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == code && $0.location == location })
        if !numericValue {
            // The generated invariant reader defers URI metadata. The typed graph already refuses the key.
            let withMetadata = try mutateLaterEntryKey(original.json) {
                $0["extension"] = [["url": "nested-test", "valueString": "synthetic"]]
                $0["_url"] = ["id": "primitive-id"]
            }
            let entries = try #require(LosslessJSONValue(parsing: withMetadata).object?["entry"]?.array)
            #expect(BundleWrittenEntryChecks.entryKeyFailure(entries[1], at: 1) == nil)
            let typedRefusal = WearableProfileValidator.validate(graphJSON: withMetadata, kind: kind)
            #expect(typedRefusal.outcome == .invalid)
            #expect(typedRefusal.diagnostics.contains { $0.code == "mobile-exchange.entry-key" })
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test(arguments: ["bundle", "entry", "extension"])
    func unknownModifierDefersWrittenEntryKeyDiagnostic(scope: String) throws {
        let original = try record()
        let unknown = [["url": "https://example.org/unknown", "valueBoolean": true]] as [[String: Any]]
        let invalid = try mutateLaterEntryKey(original.json) { key in
            var identifier = try #require(key["valueIdentifier"] as? [String: Any])
            identifier["value"] = 123
            key["valueIdentifier"] = identifier
            if scope == "extension" { key["modifierExtension"] = unknown }
        }
        let altered = try mutate(invalid) { root in
            if scope == "bundle" {
                root["modifierExtension"] = unknown
            } else if scope == "entry" {
                var entries = try #require(root["entry"] as? [[String: Any]])
                entries[1]["modifierExtension"] = unknown
                root["entry"] = entries
            }
        }
        let result = WearableProfileValidator.validate(graphJSON: altered, kind: .active)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.graph-model-decode" })
        #expect(!result.diagnostics.contains { $0.location == "Bundle.entry[1].extension[1].valueIdentifier.value" })
    }

    @Test
    func entryKeyWithoutTypePreservesGraphRefusal() throws {
        let original = try record()
        let invalid = try mutateLaterEntryKey(original.json) { key in
            var identifier = try #require(key["valueIdentifier"] as? [String: Any])
            identifier.removeValue(forKey: "type")
            key["valueIdentifier"] = identifier
        }
        let result = WearableProfileValidator.validate(graphJSON: invalid, kind: .active)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains { $0.code == "mobile-exchange.entry-key" })
    }

    @Test(arguments: [false, true])
    func attributesOriginalOccurrencesAndPreservesFallback(reverse: Bool) throws {
        let record = try record()
        let input = try mutate(record.json) { root in
            if reverse {
                let entries = try #require(root["entry"] as? [[String: Any]])
                root["entry"] = Array(entries.reversed())
            }
        }
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspected.evidence)
        let entries = try #require(graph.bundle.entry)
        let provenance = try #require(entries.firstIndex {
            if case .provenance? = $0.resource {
                return true
            }
            return false
        })
        #expect(inspected.result == WearableProfileValidator.validate(graph: graph))
        #expect(graph.json == input)
        #expect(evidence.bundleSHA256 == Data(SHA256.hash(data: input)))
        #expect(evidence.entryKeyStructures.map(\.entryIndex) == Array(entries.indices))
        #expect(evidence.entryKeyStructures.allSatisfy {
            $0.extensionIndex == 0
                && $0.structure.invariantFindings.contains { $0.rule.id == 1942 && $0.passed }
                && !$0.structure.complete
        })
        #expect(evidence.inventorySHA256 == GeneratedProfileValidation.coverageSHA256)
        #expect(evidence.bundle.identity == [
            "org.grovealliance.fhir.mobile#0.10.0", "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle", "0.10.0"
        ])
        let headerRules = [16711, 16712, 16721, 16783, 16786, 16787, 16788, 16789, 16790, 16792, 16793, 16795, 16839]
        let hasEntryKeyBinding = GeneratedProfileValidation.exchangeEntryKeyRoleType.binding != nil
        let entryRules = [
            16836, 16842, 16850, 16851, 16852, 16853, 16855, 16856, 16858, 16859,
            16872, 16873, 16874, 16876, 16877, 16879, 16881, 16882, 16884
        ] + (hasEntryKeyBinding ? [16861] : [])
        let absentRootRules = [16716, 16728, 16742, 16748, 16752, 16755, 16757, 16782, 16810]
        let absentEntryRules = [16841, 16846, 16869, 16870] + Self.absentEntryBranchRules
        let expectedRules = Array(16686...16709) + [16834, 16835] + headerRules + entryRules + absentRootRules + absentEntryRules
        #expect(evidence.bundle.findings.map(\.rule.id) == expectedRules.sorted())
        for finding in evidence.bundle.findings {
            if headerRules.contains(finding.rule.id) {
                #expect(finding.status == .verified && finding.entryIndices.isEmpty)
            } else if entryRules.contains(finding.rule.id) {
                #expect(finding.status == .verified && finding.entryIndices == Array(entries.indices))
            } else if absentRootRules.contains(finding.rule.id) {
                #expect(finding.status == .notApplicable && finding.entryIndices.isEmpty)
            } else if absentEntryRules.contains(finding.rule.id) {
                #expect(finding.status == .notApplicable && finding.entryIndices == Array(entries.indices))
            }
        }
        #expect(evidence.bundle.effectiveRuleCount == 339)
        #expect(evidence.bundle.unmappedRuleCount == (hasEntryKeyBinding ? 175 : 176))
        #expect(evidence.bundle.effectiveReferenceCount == 58)
        let expectedAbsent = Array(4163...4174) + Array(4176...4208) + [4210, 4212]
        #expect(evidence.bundle.inapplicableReferences.map(\.id) == expectedAbsent)
        let metaReferenceID = GeneratedProfileValidation.exchangeProfileOnlyMetaReference.id
        let resourceReferenceID = GeneratedProfileValidation.exchangeEntryBaseResourceReference.id
        let closedEnvelopeReferences = hasEntryKeyBinding ? [4157, 4158, 4159, 4160, 4161] : []
        let verifiedReferences = closedEnvelopeReferences + [4162, resourceReferenceID, metaReferenceID, 4211, 4213, 4214]
        #expect(evidence.bundle.verifiedReferences.map(\.id) == verifiedReferences)
        #expect(evidence.bundle.unverifiedReferenceCount == (hasEntryKeyBinding ? 0 : 5))
        #expect(evidence.bundle.findings.first { $0.rule.id == 16697 }?.entryIndices == [provenance])
        #expect(evidence.bundle.findings.first { $0.rule.id == 16691 }?.status == .notApplicable)
        let conversion = try #require(evidence.provenances.first)
        #expect(conversion.entryIndex == provenance)
        #expect(conversion.profile?.findings.allSatisfy { $0.status == .verified && $0.entryIndices == [provenance] } == true)
        #expect(conversion.referenceObligations.allSatisfy { !$0.complete })
        #expect(!evidence.complete)
        #expect(inspected.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func conversionRolePatternsPreserveOriginalOccurrenceAndFallback() throws {
        try checkConversionRolePatterns(extraCoding: false)
        try checkConversionRolePatterns(extraCoding: true)
    }

    private func checkConversionRolePatterns(extraCoding: Bool) throws {
        let input = try mutate(record().json) { bundle in
            var entries = try #require(bundle["entry"] as? [[String: Any]])
            let index = try #require(entries.firstIndex {
                ($0["resource"] as? [String: Any])?["resourceType"] as? String == "Provenance"
            })
            if extraCoding {
                var root = try #require(entries[index]["resource"] as? [String: Any])
                var agents = try #require(root["agent"] as? [[String: Any]])
                var type = try #require(agents.first?["type"] as? [String: Any])
                var codings = try #require(type["coding"] as? [[String: Any]])
                codings.append(["system": "https://example.org/participation", "code": "other"])
                type["coding"] = codings
                agents[0]["type"] = type
                root["agent"] = agents
                entries[index]["resource"] = root
            }
            bundle["entry"] = Array(entries.reversed())
        }
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let checked = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(checked.evidence)
        let conversion = try #require(evidence.provenances.first)
        let profile = try #require(conversion.profile)
        let entries = try #require(graph.bundle.entry)
        let index = try #require(entries.firstIndex {
            if case .provenance? = $0.resource {
                return true
            }
            return false
        })
        #expect(conversion.entryIndex == index)
        let assembler = profile.findings.first { $0.rule.id == 1652 }
        if extraCoding {
            #expect(assembler == nil)
            #expect(checked.result.diagnostics.contains {
                $0.code == "profile.additional-terminology"
                    && $0.location == "Bundle.entry[\(index)].resource.agent[0].type"
            })
        } else {
            let finding = try #require(assembler)
            #expect(finding.rule.fingerprint == "e2720c872d09f2a788e62c599118106d61b5c61808c1531d7b9e51b6f3f27711")
            #expect(finding.status == .verified && finding.entryIndices == [index])
            #expect(finding.resourceLocation == "Provenance.agent[0].type")
        }
        let role = try #require(profile.findings.first { $0.rule.id == 1700 })
        #expect(role.rule.fingerprint == "c64de18a13d850cc9e2a244f6f4624771f040e10880d3a89a69277fa3297b8af")
        #expect(role.status == .verified && role.entryIndices == [index])
        #expect(role.resourceLocation == "Provenance.entity[0].role")
        #expect(checked.result == WearableProfileValidator.validate(graph: graph))
        #expect(checked.result.outcome == .indeterminate)
        #expect(!profile.complete && !evidence.complete && !WearableProfileValidator.admissionQualified)
    }

    @Test
    func conversionRolePatternsKeepNonzeroAssemblerIndex() throws {
        let graph = try ExchangeGraph(validating: record().json, kind: .active)
        let result = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let provenance = try #require(result.evidence?.provenances.first)
        let identity = try #require(provenance.profile?.identity)
        let root = try #require(LosslessJSONValue(parsing: graph.json).object)
        let entries = try #require(root["entry"]?.array)
        var written = try #require(entries[provenance.entryIndex].object?["resource"]?.object)
        let assembler = try #require(written["agent"]?.array?.first)
        var sibling = try #require(assembler.object)
        var siblingType = try #require(sibling["type"]?.object)
        var coding = try #require(siblingType["coding"]?.array?.first?.object)
        coding["code"] = .string("author")
        siblingType["coding"] = .array([.object(coding)])
        sibling["type"] = .object(siblingType)
        written["agent"] = .array([.object(sibling), assembler])

        let exact = try #require(StructuralRuleEvaluator.evaluate(.object(written), profileIdentity: identity))
        let verified = ConversionProvenanceValidation.rolePatternOccurrences(in: written, structure: exact)
        #expect(verified.contains { $0.ruleID == 1652 && $0.location == "Provenance.agent[1].type" })
        #expect(verified.contains { $0.ruleID == 1700 && $0.location == "Provenance.entity[0].role" })

        sibling["_type"] = .object(["id": .string("companion")])
        written["agent"] = .array([.object(sibling), assembler])
        let unresolved = try #require(StructuralRuleEvaluator.evaluate(.object(written), profileIdentity: identity))
        let deferred = ConversionProvenanceValidation.rolePatternOccurrences(in: written, structure: unresolved)
        #expect(!deferred.contains { $0.ruleID == 1652 })
        #expect(deferred.contains { $0.ruleID == 1700 })

        sibling.removeValue(forKey: "_type")
        let modifier: LosslessJSONValue = .object([
            "url": .string("https://example.org/fhir/modifier"),
            "valueBoolean": .boolean(true)
        ])
        sibling["modifierExtension"] = .array([modifier])
        written["agent"] = .array([.object(sibling), assembler])
        let modified = try #require(StructuralRuleEvaluator.evaluate(.object(written), profileIdentity: identity))
        let unsupported = ConversionProvenanceValidation.rolePatternOccurrences(in: written, structure: modified)
        #expect(unsupported.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_ENTRY_BRANCH_PROOF_DIR"] != nil))
    func rejectsOfficialCollectionEntryOperationControls() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_ENTRY_BRANCH_PROOF_DIR"])
        let corpus = [
            ("search", "8d50746f7a7913df1730d805251d0d568ec7a96061e33bed32370db66b36d7e1"),
            ("request", "9cd4e4516f9f1ebf17d1d6682f1e241e015f3d07609702f578c5fc11e065c549"),
            ("response", "a58074e427804258fac7ae60009ab7b4281122e59e18d355b5ef697000f96dfe")
        ]
        for (branch, digest) in corpus {
            let file = URL(fileURLWithPath: directory).appendingPathComponent("healthkit-collection-entry-\(branch).json")
            let bytes = try Data(contentsOf: file)
            try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == digest)
            #expect(throws: ExchangeGraphError.self) {
                _ = try ExchangeGraph(validating: bytes, kind: .active)
            }
            let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "mobile-exchange.collection-entry-operation" })
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_REPINNED_BUNDLE_PROOF_DIR"] != nil))
    func withingsCollectionsPreserveEnvelopeAndUnitDecisions() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_REPINNED_BUNDLE_PROOF_DIR"])
        let originals = ["withings-heart-rate-retained.json", "withings-blood-pressure-retained.json"]
        for filename in originals {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(filename))
            let graph = try ExchangeGraph(validating: bytes, kind: .active)
            let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
            let evidence = try #require(inspection.evidence)
            let coverage = try #require(evidence.activeEnvelopeCoverage)
            #expect(evidence.inventorySHA256 == GeneratedProfileValidation.coverageSHA256)
            #expect(evidence.bundleSHA256 == Data(SHA256.hash(data: bytes)))
            #expect(coverage.failedRuleIDs.isEmpty)
            #expect(coverage.unresolvedRuleIDs.isEmpty)
            #expect(coverage.unresolvedReferenceIDs.isEmpty)
            #expect(inspection.result.outcome == .indeterminate)
        }
        struct InvalidUnitFixture {
            let filename: String
            let code: String
            let path: String
        }
        let invalidUnits: [InvalidUnitFixture] = [
            .init(
                filename: "withings-heart-rate-wrong-unit.json",
                code: "mobile-output.fixed-quantity-unit",
                path: "valueQuantity.code"
            ),
            .init(
                filename: "withings-blood-pressure-wrong-unit.json",
                code: "profile.quantity-unit",
                path: "component[0].valueQuantity"
            ),
            .init(
                filename: "withings-blood-pressure-wrong-diastolic-unit.json",
                code: "profile.quantity-unit",
                path: "component[1].valueQuantity"
            )
        ]
        for fixture in invalidUnits {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(fixture.filename))
            let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains {
                $0.code == fixture.code && $0.location == "Bundle.entry[0].resource." + fixture.path
            }, "\(fixture.filename): \(result.diagnostics)")
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_ACTIVE_BUNDLE_PROOF_DIR"] != nil))
    func exactTenEntryCollectionPreservesGeneratedOccurrencesAndVerdicts() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_ACTIVE_BUNDLE_PROOF_DIR"])
        struct Fixture {
            enum Collection {
                case checked(hasTotal: Bool)
                case rejectedBeforeGraph
            }

            let filename: String
            let digest: String
            let collection: Collection
            let outcome: ProfileValidationResult.Outcome
        }
        let corpus = [
            Fixture(
                filename: "healthkit-retained.json",
                digest: "f394fba24dcb14c40112ccbeeb049bc83d9f667a5e076ad7395e155ccb15b854",
                collection: .checked(hasTotal: false),
                outcome: .indeterminate
            ),
            Fixture(
                filename: "healthkit-collection-total.json",
                digest: "874485fe7bf52147354d20678fdabbc417fae90f7121c5999fa9ddeeb7d8bb9c",
                collection: .checked(hasTotal: true),
                outcome: .invalid
            ),
            Fixture(
                filename: "healthkit-wrong-unit.json",
                digest: "23201b7c0fcae63e54384906ff8b756b4ae9ead136e62e0a70ffafc3d03925a4",
                collection: .rejectedBeforeGraph,
                outcome: .invalid
            )
        ]
        for fixture in corpus {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(fixture.filename))
            try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == fixture.digest)
            guard case .checked(let collectionHasTotal) = fixture.collection else {
                // Fixed-unit refusals occur before a checked graph can supply evidence.
                let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
                #expect(result.outcome == fixture.outcome)
                #expect(result.diagnostics.contains {
                    $0.code == "mobile-output.fixed-quantity-unit" && $0.location == "Bundle.entry[0].resource.valueQuantity.code"
                })
                continue
            }
            let graph = try ExchangeGraph(validating: bytes, kind: .active)
            #expect(graph.bundle.entry?.count == 10)
            let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
            let evidence = try #require(inspection.evidence)
            let structure = try #require(evidence.bundleStructure)
            let bindings = try #require(evidence.bundleRequiredBindings)
            #expect(structure.identity == evidence.bundle.identity && structure.inventorySHA256 == evidence.inventorySHA256)
            #expect(bindings.identity == evidence.bundle.identity && bindings.inventorySHA256 == evidence.inventorySHA256)
            let graphEntryElement = try #require(evidence.bundle.findings.first { $0.rule.id == 16836 })
            #expect(graphEntryElement.status == .verified)
            let checkedEntryElements = structure.invariantFindings.filter { $0.rule.id == 16836 }
            #expect(checkedEntryElements.map(\.occurrenceIndices) == (0..<10).map { [$0] })
            #expect(checkedEntryElements.allSatisfy { $0.passed && $0.rule == graphEntryElement.rule })
            #expect(!structure.unresolvedRuleIDs.contains(16836))
            let standalone = try #require(StructuralRuleEvaluator.evaluate(
                LosslessJSONValue(parsing: bytes), profileIdentity: evidence.bundle.identity
            ))
            #expect(standalone.unresolvedRuleIDs.contains(16836))
            #expect(!standalone.invariantFindings.contains { $0.rule.id == 16836 })
            #expect(structure.unmappedRuleCount == standalone.unmappedRuleCount)
            #expect(structure.unresolvedReferenceCount == standalone.unresolvedReferenceCount)
            let absentRules: Set<Int> = [16716, 16728, 16742, 16748, 16757, 16782, 16810, 16846, 16894, 16908, 16928, 16942, 16982]
            let absenceFindings = evidence.bundle.findings.filter { absentRules.contains($0.rule.id) }
            #expect(Set(absenceFindings.map(\.rule.id)) == absentRules)
            #expect(absenceFindings.count == absentRules.count)
            let allAbsent = absenceFindings.allSatisfy { $0.status == .notApplicable }
            #expect(allAbsent)
            let entryBranchFindings = evidence.bundle.findings.filter { Self.absentEntryBranchRules.contains($0.rule.id) }
            #expect(entryBranchFindings.map(\.rule.id) == Self.absentEntryBranchRules)
            #expect(entryBranchFindings.allSatisfy { $0.status == .notApplicable && $0.entryIndices == Array(0..<10) })
            let fullURLValues = structure.invariantFindings.filter { $0.rule.id == 16874 }
            #expect(fullURLValues.map(\.occurrenceIndices) == (0..<10).map { [$0, 0] })
            let fullURLsPassed = fullURLValues.allSatisfy(\.passed)
            #expect(fullURLsPassed)
            #expect(!structure.unresolvedRuleIDs.contains(16874))
            let entryPaths = (0..<10).map { [$0] }
            // The prohibited branches have max = 0. Their min = 0 rules do not prove a prohibition.
            for maximumRule in [16888, 16922, 16976] {
                let bounds = structure.findings.filter { $0.rule.id == maximumRule }
                #expect(bounds.map(\.parentIndices) == entryPaths, "Rule \(maximumRule)")
                #expect(bounds.allSatisfy { $0.passed && $0.occurrenceCount == 0 }, "Rule \(maximumRule)")
            }
            let optionalRequest = structure.findings.filter { $0.rule.id == 16923 }
            #expect(optionalRequest.map(\.parentIndices) == entryPaths)
            #expect(optionalRequest.allSatisfy { $0.passed && $0.occurrenceCount == 0 })
            #expect(inspection.result == WearableProfileValidator.validate(graph: graph))
            #expect(inspection.result.outcome == fixture.outcome)
            #expect(inspection.result.diagnostics.contains { $0.code == "bdl-1" && $0.location == "Bundle.total" } == collectionHasTotal)
            let coverage = try #require(evidence.activeEnvelopeCoverage)
            let classified = coverage.verifiedRuleIDs + coverage.failedRuleIDs + coverage.notApplicableRuleIDs
                + coverage.unresolvedRuleIDs + coverage.annotationRuleIDs + coverage.actorPolicyRuleIDs
            #expect(classified.count == 339)
            #expect(Set(classified).count == 339)
            let rootBounds = evidence.bundle.findings.filter { [16711, 16712].contains($0.rule.id) }
            #expect(rootBounds.map(\.rule.id) == [16711, 16712])
            #expect(rootBounds.allSatisfy { $0.status == .verified && $0.entryIndices.isEmpty })
            let metaType = try #require(evidence.bundle.findings.first { $0.rule.id == 16721 })
            #expect(metaType.status == .verified && metaType.entryIndices.isEmpty)
            #expect(coverage.verifiedRuleIDs.contains(16721))
            let metaReference = GeneratedProfileValidation.exchangeProfileOnlyMetaReference
            #expect(evidence.bundle.verifiedReferences.contains(metaReference))
            #expect(!coverage.unresolvedReferenceIDs.contains(metaReference.id))
            #expect(coverage.verifiedRuleIDs.contains(16783))
            #expect(coverage.verifiedRuleIDs.contains(16888))
            #expect(coverage.verifiedRuleIDs.contains(16922))
            #expect(coverage.verifiedRuleIDs.contains(16976))
            #expect(coverage.failedRuleIDs == (collectionHasTotal ? [16686] : []))
            #expect(coverage.notApplicableRuleIDs.contains(16755))
            let nonModifierRules = [16710, 16718, 16785, 16791, 16837, 16849, 16857, 16871, 16875, 16880]
            #expect(Set(nonModifierRules).isSubset(of: coverage.annotationRuleIDs))
            #expect(!coverage.annotationRuleIDs.contains(16752))
            #expect(coverage.notApplicableRuleIDs.contains(16752))
            let orderMeaning = try #require(evidence.bundle.findings.first { $0.rule.id == 16841 })
            #expect(orderMeaning.status == .notApplicable && orderMeaning.entryIndices == Array(0..<10))
            #expect(coverage.notApplicableRuleIDs.contains(16841))
            #expect(coverage.verifiedRuleIDs.contains(16836))
            #expect(coverage.verifiedRuleIDs.contains(16855))
            #expect(coverage.annotationRuleIDs.contains(16854))
            let hasEntryKeyBinding = GeneratedProfileValidation.exchangeEntryKeyRoleType.binding != nil
            let unresolvedRules = hasEntryKeyBinding ? [] : [16861]
            #expect(coverage.unresolvedRuleIDs.filter { $0 != 16798 } == unresolvedRules)
            #expect(collectionHasTotal || !coverage.unresolvedRuleIDs.contains(16798))
            #expect(evidence.bundle.verifiedReferences.contains(GeneratedProfileValidation.exchangeEntryBaseResourceReference))
            let referencesRequiringProof = hasEntryKeyBinding
                ? (collectionHasTotal ? [4157, 4212] : [])
                : [4157, 4158, 4159, 4160, 4161] + (collectionHasTotal ? [4212] : [])
            #expect(coverage.unresolvedReferenceIDs == referencesRequiringProof)
            #expect(!evidence.complete && !WearableProfileValidator.admissionQualified)
            #expect(evidence.entryKeyStructures.map(\.entryIndex) == Array(0..<10))
            #expect(evidence.entryKeyStructures.allSatisfy { entry in
                entry.extensionIndex == 0 && entry.structure.inventorySHA256 == evidence.inventorySHA256
                    && entry.structure.findings.filter { $0.occurrenceCount == 0 }.count == 14
                    && entry.structure.findings.filter { $0.occurrenceCount == 1 }.count == (hasEntryKeyBinding ? 21 : 20)
                    && entry.structure.findings.contains { $0.rule == GeneratedProfileValidation.exchangeEntryKeyContext && $0.passed }
                    && Set([2022, 2034, 2035, 16155]).isSubset(of: entry.structure.findings.map(\.rule.id))
                    && entry.structure.invariantFindings.contains { $0.rule.id == 16164 && $0.passed }
                    && entry.structure.notApplicableRuleIDs.count == 24
                    && Set([1955, 13557]).isSubset(of: entry.structure.notApplicableRuleIDs)
                    && entry.structure.findings.allSatisfy(\.passed)
                    && entry.inapplicableReferences.map(\.id) == [535, 3525, 4056, 4057, 4058, 4061, 4062]
                    && entry.verifiedReferences.map(\.id) == (hasEntryKeyBinding
                        ? [474, 3571, 4055, 4059, 4060, 4063] : [3571, 4060, 4063])
                    && !entry.structure.complete
            })
            if let directory = ProcessInfo.processInfo.environment["GROVE_ENVELOPE_EVIDENCE_DIR"] {
                let entryKeyReports = evidence.entryKeyStructures.map { entry -> [String: Any] in
                    let structure = entry.structure
                    let verified = structure.findings.filter(\.passed).map(\.rule.id)
                        + structure.invariantFindings.filter(\.passed).map(\.rule.id)
                    let failed = structure.findings.filter { !$0.passed }.map(\.rule.id)
                        + structure.invariantFindings.filter { !$0.passed }.map(\.rule.id)
                    return [
                        "entryIndex": entry.entryIndex,
                        "extensionIndex": entry.extensionIndex,
                        "identity": structure.identity,
                        "effectiveRuleCount": structure.effectiveRuleCount,
                        "unmappedRuleCount": structure.unmappedRuleCount,
                        "verifiedRuleIDs": Set(verified).sorted(),
                        "failedRuleIDs": Set(failed).sorted(),
                        "notApplicableRuleIDs": structure.notApplicableRuleIDs,
                        "unresolvedRuleIDs": structure.unresolvedRuleIDs,
                        "unresolvedReferenceCount": structure.unresolvedReferenceCount,
                        "inapplicableReferenceIDs": entry.inapplicableReferences.map(\.id),
                        "verifiedReferenceIDs": entry.verifiedReferences.map(\.id),
                        "unresolvedProfileReferenceIDs": structure.unresolvedProfileReferenceIDs,
                        "complete": structure.complete
                    ]
                }
                let report = try JSONSerialization.data(withJSONObject: [
                    "inputSHA256": fixture.digest,
                    "inventorySHA256": evidence.inventorySHA256,
                    "identity": evidence.bundle.identity,
                    "verifiedRuleIDs": coverage.verifiedRuleIDs,
                    "failedRuleIDs": coverage.failedRuleIDs,
                    "notApplicableRuleIDs": coverage.notApplicableRuleIDs,
                    "unresolvedRuleIDs": coverage.unresolvedRuleIDs,
                    "annotationRuleIDs": coverage.annotationRuleIDs,
                    "actorPolicyRuleIDs": coverage.actorPolicyRuleIDs,
                    "unresolvedReferenceIDs": coverage.unresolvedReferenceIDs,
                    "entryKeyStructures": entryKeyReports,
                    "complete": evidence.complete,
                    "admissionQualified": WearableProfileValidator.admissionQualified
                ], options: [.prettyPrinted, .sortedKeys])
                let output = URL(fileURLWithPath: directory).appendingPathComponent(fixture.filename)
                try report.write(to: output, options: .atomic)
            }
        }
    }

    @Test
    func entryKeyAbsenceRequiresMissingOriginalMembersAndAnUnambiguousIdentifier() throws {
        let url = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
        let useAndPeriod = Set([16156, 16157, 16158, 16160, 16161, 16162, 16173, 16174, 16175, 16176, 16177])
        let identifier: LosslessJSONValue = .object(["use": .string("old"), "_period": .object(["id": .string("period")])])
        for key: [String: LosslessJSONValue] in [
            ["url": .string(url), "valueIdentifier": identifier],
            ["url": .string(url), "valueIdentifier": .object([:]), "valueString": .string("competing")]
        ] {
            let entry: [String: LosslessJSONValue] = ["extension": .array([.object(key)])]
            let structure = try #require(BundleWrittenEntryChecks.entryKeyStructure(in: entry)).structure
            #expect(useAndPeriod.isDisjoint(with: structure.notApplicableRuleIDs))
            #expect(useAndPeriod.isDisjoint(with: structure.findings.map(\.rule.id)))
        }
    }

    @Test
    func entryKeyExtensionSlicingDefersWhenAnOccurrenceIsWritten() throws {
        let url = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
        let nested: LosslessJSONValue = .array([.object(["url": .string("extra"), "valueString": .string("v")])])
        let rootOccurrence: LosslessJSONValue = .object(["url": .string(url), "extension": nested])
        let identifierOccurrence: LosslessJSONValue = .object([
            "url": .string(url), "valueIdentifier": .object(["extension": nested])
        ])

        for (id, item) in [(1955, rootOccurrence), (13557, identifierOccurrence)] {
            let evidence = try #require(BundleWrittenEntryChecks.entryKeyStructure(in: ["extension": .array([item])]))
            #expect(evidence.structure.unresolvedRuleIDs.contains(id))
            #expect(!evidence.structure.notApplicableRuleIDs.contains(id))
        }
    }

    @Test
    func entryKeyEvidenceRequiresOneUnambiguousWrittenOccurrence() throws {
        let url = BundleWrittenEntryChecks.entryKeyURL
        let unrelated: LosslessJSONValue = .object(["url": .string("urn:example:unrelated")])
        let key: LosslessJSONValue = .object([
            "url": .string(url),
            "valueIdentifier": .object(["system": .string("urn:example:key"), "value": .string("key")])
        ])
        let entry: [String: LosslessJSONValue] = ["extension": .array([unrelated, key])]
        let occurrence = try #require(BundleWrittenEntryChecks.occurrence(in: entry, url: url))
        #expect(occurrence.identifier != nil)
        let detached = try #require(BundleWrittenEntryChecks.entryKeyStructure(in: entry, occurrence: occurrence))
        #expect(detached.offset == 1)
        #expect(detached.structure.unresolvedRuleIDs.contains(GeneratedProfileValidation.exchangeEntryKeyContext.id))
        for other in [key, .object(["url": .string(url), "_url": .object(["id": .string("other")])]), .object([:])] {
            let entry: [String: LosslessJSONValue] = ["extension": .array([key, other])]
            #expect(BundleWrittenEntryChecks.occurrence(in: entry, url: url) == nil)
            #expect(BundleWrittenEntryChecks.entryKeyStructure(in: entry) == nil)
        }
    }

    @Test
    func entryKeyLiteralEvidenceDefersExtendedOrUnsupportedPrimitives() throws {
        let url = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
        let key: [String: LosslessJSONValue] = [
            "url": .string(url), "_url": .object(["id": .string("metadata")]),
            "valueIdentifier": .object(["system": .string("http://[zz]"), "value": .string("original")])
        ]
        let entry: [String: LosslessJSONValue] = ["extension": .array([.object(key)])]
        let evidence = try #require(BundleWrittenEntryChecks.entryKeyStructure(in: entry))
        let verified = Set(evidence.structure.findings.filter(\.passed).map(\.rule.id))
        #expect(Set([16184, 2021, 13795]).isDisjoint(with: verified))
        #expect(verified.contains(16172))
        #expect(evidence.verifiedReferences.map(\.id) == [4063])
    }

    @Test
    func entryKeyRoleDatatypeDefersAdditionalCodingFieldsAndShadowedType() throws {
        let url = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
        let coding: [String: LosslessJSONValue] = [
            "system": .string(Canonicals.identifierRoleCodeSystemValue), "code": .string("record-version")
        ]
        let type: LosslessJSONValue = .object(["coding": .array([.object(coding)])])
        var displayCoding = coding
        displayCoding["display"] = .string("Display")
        let extendedType: LosslessJSONValue = .object(["coding": .array([.object(displayCoding)])])
        let controls: [[String: LosslessJSONValue]] = [
            ["type": type, "_type": .object(["id": .string("metadata")])],
            ["type": extendedType]
        ]
        for identifier in controls {
            let item: LosslessJSONValue = .object(["url": .string(url), "valueIdentifier": .object(identifier)])
            let evidence = try #require(BundleWrittenEntryChecks.entryKeyStructure(in: ["extension": .array([item])]))
            #expect(!evidence.verifiedReferences.contains { $0.id == 4060 })
        }
    }

    @Test
    func entryKeyBindingRequiresReviewedCodingOnABundleEntry() throws {
        let sourceOutput: LosslessJSONValue = .object([
            "system": .string(Canonicals.identifierRoleCodeSystemValue), "code": .string("source-output")
        ])
        let retraction: LosslessJSONValue = .object([
            "system": .string(Canonicals.identifierRoleCodeSystemValue), "code": .string("record-retraction")
        ])
        let hasPolicy = GeneratedProfileValidation.exchangeEntryKeyRoleType.binding != nil
        let supportedSystem = "https://example.org/source"
        struct BindingCase {
            let codings: [LosslessJSONValue]
            let system: String
            let inBundleEntry: Bool
            let binding: Bool
            let closed: Bool
        }
        let controls: [BindingCase] = [
            .init(codings: [sourceOutput], system: supportedSystem, inBundleEntry: true, binding: hasPolicy, closed: hasPolicy),
            .init(codings: [sourceOutput], system: "urn:example:key", inBundleEntry: true, binding: hasPolicy, closed: false),
            .init(codings: [sourceOutput], system: supportedSystem, inBundleEntry: false, binding: false, closed: false),
            .init(codings: [retraction], system: supportedSystem, inBundleEntry: true, binding: false, closed: false),
            .init(codings: [sourceOutput, retraction], system: supportedSystem, inBundleEntry: true, binding: false, closed: false)
        ]
        for control in controls {
            let key: LosslessJSONValue = .object([
                "url": .string(BundleWrittenEntryChecks.entryKeyURL),
                "valueIdentifier": .object([
                    "system": .string(control.system), "value": .string("synthetic"),
                    "type": .object(["coding": .array(control.codings)])
                ])
            ])
            let evidence = try #require(BundleWrittenEntryChecks.entryKeyStructure(
                in: ["extension": .array([key])], inBundleEntry: control.inBundleEntry
            ))
            #expect(evidence.structure.findings.contains { $0.rule.id == 16163 && $0.passed } == control.binding)
            #expect(evidence.verifiedReferences.contains { $0.id == 4059 } == control.binding)
            #expect(evidence.verifiedReferences.contains { $0.id == 4055 } == control.closed)
            #expect(evidence.verifiedReferences.contains { $0.id == 474 } == control.closed)
            let entry = BundleRuleEvidence.EntryKeyStructure(
                entryIndex: 0,
                extensionIndex: evidence.offset,
                structure: evidence.structure,
                inapplicableReferences: evidence.inapplicableReferences,
                verifiedReferences: evidence.verifiedReferences
            )
            let closure = GeneratedProfileValidation.exchangeEntryKeyRoleType.binding?.envelope
            #expect((closure?.covers(entry) ?? false) == control.closed)
        }
    }

    @Test
    func entryKeyIdentifierChoiceNeedsAnUnambiguousClosedObject() throws {
        let url = "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
        let coding: LosslessJSONValue = .object([
            "system": .string(Canonicals.identifierRoleCodeSystemValue),
            "code": .string("record-version")
        ])
        let type: LosslessJSONValue = .object(["coding": .array([coding])])
        let identifier: [String: LosslessJSONValue] = [
            "type": type, "system": .string("https://example.org/source"), "value": .string("opaque-value")
        ]
        var unknownChild = identifier
        unknownChild["unknown"] = .string("extra")
        let controls: [[String: LosslessJSONValue]] = [
            ["url": .string(url), "valueIdentifier": .object(unknownChild)],
            ["url": .string(url), "valueIdentifier": .object(identifier), "valueString": .string("competing")]
        ]
        for item in controls {
            let evidence = try #require(BundleWrittenEntryChecks.entryKeyStructure(in: ["extension": .array([.object(item)])]))
            #expect(Set([2022, 2034, 2035, 16155]).isDisjoint(with: evidence.structure.findings.map(\.rule.id)))
        }
    }

    @Test
    func envelopeStatusRequiresConsistentCompleteEvidence() {
        typealias Coverage = BundleRuleEvidence
        #expect(Coverage.reconciledStatus([.verified], fingerprintsAgree: true) == .verified)
        #expect(Coverage.reconciledStatus([.notApplicable], fingerprintsAgree: true) == .notApplicable)
        #expect(Coverage.reconciledStatus([.verified, .failed], fingerprintsAgree: true) == .failed)
        #expect(Coverage.reconciledStatus([.verified, .unresolved], fingerprintsAgree: true) == .unresolved)
        #expect(Coverage.reconciledStatus([.verified, .notApplicable], fingerprintsAgree: true) == .unresolved)
        #expect(Coverage.reconciledStatus([.verified], fingerprintsAgree: false) == .unresolved)
        #expect(Coverage.reconciledStatus([], fingerprintsAgree: true) == .unresolved)
    }

    @Test
    func unknownEntryModifierWithholdsCheckedEntryElementWitness() throws {
        let record = try record()
        let altered = try mutate(record.json) { root in
            var entries = try #require(root["entry"] as? [[String: Any]])
            try #require(!entries.isEmpty)
            entries[0]["modifierExtension"] = [["url": "https://example.org/unknown", "valueBoolean": true]]
            root["entry"] = entries
        }
        let graph = try ExchangeGraph(validating: altered, kind: .active)
        let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        #expect(inspection.evidence?.activeEnvelopeCoverage == nil)
        let structure = try #require(inspection.evidence?.bundleStructure)
        #expect(structure.unresolvedRuleIDs.contains(16836))
        #expect(!structure.invariantFindings.contains { $0.rule.id == 16836 })
        #expect(inspection.result == WearableProfileValidator.validate(graph: graph))
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func collectionTotalFailsAndExtraClaimDefers() throws {
        let record = try record()
        let total = try mutate(record.json) { $0["total"] = 1 }
        let graph = try ExchangeGraph(validating: total, kind: .active)
        let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspection.evidence)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16686 }?.status == .failed)
        #expect(inspection.result == WearableProfileValidator.validate(graphJSON: total, kind: .active))
        #expect(inspection.result.outcome == .invalid)
        #expect(inspection.result.diagnostics.first?.code == "bdl-1")
        #expect(inspection.result.diagnostics.first?.location == "Bundle.total")
        let extraClaim = try mutate(record.json) { root in
            var meta = try #require(root["meta"] as? [String: Any])
            var claims = try #require(meta["profile"] as? [String])
            claims.append("https://example.org/unsupported-bundle")
            meta["profile"] = claims
            root["meta"] = meta
        }
        let extra = try ExchangeGraph(validating: extraClaim, kind: .active)
        let result = WearableProfileValidator.validateWithBundleRuleEvidence(graph: extra)
        #expect(result.evidence == nil)
        #expect(result.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
    }

    @Test
    func presentLinksAndOtherExtensionsRetainTheirOwnObligations() throws {
        let input = try mutate(record().json) { root in
            var entries = try #require(root["entry"] as? [[String: Any]])
            var extensions = try #require(entries.first?["extension"] as? [[String: Any]])
            extensions.append(["url": "https://example.org/study-note", "valueString": "synthetic"])
            entries[0]["extension"] = extensions
            entries[0]["link"] = [["relation": "self", "url": "https://example.org/entry"]]
            root["entry"] = entries
        }
        let checked = try ExchangeGraph(validating: input, kind: .active)
        let evidence = try #require(WearableProfileValidator.validateWithBundleRuleEvidence(graph: checked).evidence)
        func status(_ id: Int) -> BundleRuleEvidence.Finding.Status? {
            evidence.bundle.findings.first { $0.rule.id == id }?.status
        }
        #expect(status(16852) == .verified)
        #expect(status(16853) == .unresolved)
        #expect(status(16858) == .verified)
        #expect(status(16859) == .verified)
        #expect(status(16869) == .unresolved)
        #expect(status(16870) == .unresolved)
        #expect(!evidence.bundle.inapplicableReferences.contains { $0.id == 4163 })
    }

    @Test
    func referenceAbsenceExaminesOriginalMetadataAndAllEntries() {
        let current = GeneratedProfileValidation.exchangeReferenceAbsenceGroups
        let language = current.first { $0.member == "language" }
        #expect(language?.isAbsent(in: [:]) == true)
        #expect(language?.isAbsent(in: ["_language": .object(["id": .string("language")])]) == false)
        #expect(language?.isAbsent(in: ["language": .null]) == false)
        let assigner = current.first { $0.member == "assigner" }
        #expect(assigner?.isAbsent(in: ["identifier": .object([:])]) == true)
        #expect(assigner?.isAbsent(in: ["identifier": .array([])]) == false)
        #expect(assigner?.isAbsent(in: ["identifier": .object(["assigner": .object([:])])]) == false)
        let identifier = current.first { $0.member == "identifier" }
        let use = current.first { $0.member == "use" }
        let extensions = current.first { $0.member == "extension" }
        #expect(identifier?.isAbsent(in: ["_identifier": .object([:])]) == false)
        #expect(use?.isAbsent(in: ["identifier": .object(["_use": .object([:])])]) == false)
        #expect(extensions?.isAbsent(in: ["identifier": .object(["extension": .array([])])]) == false)
        let identifierUseRules = GeneratedProfileValidation.exchangeRuleAbsenceGroups.first {
            $0.rules.map(\.id) == [16752, 16755]
        }
        #expect(identifierUseRules?.isAbsent(in: [:]) == true)
        #expect(identifierUseRules?.isAbsent(in: ["_identifier": .object([:])]) == false)
        #expect(identifierUseRules?.isAbsent(in: ["identifier": .object([:])]) == false)
        #expect(identifierUseRules?.isAbsent(in: ["identifier": .object(["use": .string("old")])]) == false)
        let absentID = GeneratedProfileValidation.exchangeRuleAbsenceGroups.first {
            $0.rules.contains { $0.id == 16846 }
        }
        #expect(absentID?.isAbsent(in: ["entry": .array([.object([:]), .object([:])])]) == true)
        #expect(absentID?.isAbsent(in: ["entry": .array([.object([:]), .object(["_id": .object([:])])])]) == false)
        #expect(absentID?.isAbsent(in: ["entry": .array([.object([:]), .object(["id": .null])])]) == false)
        let request = current.first { $0.member == "request" }
        #expect(request?.isAbsent(in: ["entry": .array([.object([:]), .object([:])])]) == true)
        #expect(request?.isAbsent(in: ["entry": .array([.object([:]), .object(["request": .object([:])])])]) == false)
        #expect(request?.isAbsent(in: ["entry": .array([.object([:]), .null])]) == false)
        #expect(request?.isAbsent(in: ["entry": .array([.object([:])]), "_entry": .object([:])]) == false)
        for member in ["search", "request", "response"] {
            let group = GeneratedProfileValidation.exchangeRuleAbsenceGroups.first { $0.member == member }
            #expect(group?.isAbsent(in: ["entry": .array([.object([:]), .object([:])])]) == true)
            #expect(group?.isAbsent(in: ["entry": .array([.object([:]), .object([member: .null])])]) == false)
            #expect(group?.isAbsent(in: ["entry": .array([.object([:]), .object(["_" + member: .object([:])])])]) == false)
        }
        let modifiers = current.first { $0.member == "modifierExtension" }
        #expect(modifiers?.isAbsent(in: ["entry": .array([.object([:]), .object(["modifierExtension": .array([])])])]) == false)
    }

    @Test
    func profileOnlyMetaRequiresAnExactOriginalClaim() {
        let canonical = GeneratedProfileValidation.exchangeEnvelopeIdentity[1]
        let claim = LosslessJSONValue.string(canonical)
        let meta: LosslessJSONValue = .object(["profile": .array([claim])])
        #expect(BundleWrittenEntryChecks.hasProfileOnlyMeta(in: ["meta": meta], canonical: canonical))
        for member in ["_meta", "modifierExtension", "_implicitRules"] {
            #expect(!BundleWrittenEntryChecks.hasProfileOnlyMeta(in: ["meta": meta, member: .null], canonical: canonical))
        }
        for extra in [
            ["tag": LosslessJSONValue.array([])],
            ["_profile": .array([.null])],
            ["profile": .array([claim, .null])],
            ["profile": .array([.string(canonical + "|0.10.0")])]
        ] {
            let members = ["profile": .array([claim])].merging(extra) { _, replacement in replacement }
            #expect(!BundleWrittenEntryChecks.hasProfileOnlyMeta(in: ["meta": .object(members)], canonical: canonical))
        }
    }

    @Test
    func resourceBaseReferenceRequiresEveryOriginalEntry() {
        let profiles: LosslessJSONValue = .array([
            .string("https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate"),
            .string("https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-observation")
        ])
        let observation: [String: LosslessJSONValue] = [
            "resourceType": .string("Observation"), "meta": .object(["profile": profiles])
        ]
        let study: LosslessJSONValue = .object(["resource": .object(["resourceType": .string("ResearchStudy")])])
        func verified(_ observation: [String: LosslessJSONValue], types: [String?] = ["Observation", "ResearchStudy"]) -> Bool {
            BundleWrittenEntryChecks.hasBaseResourceFields(
                in: ["entry": .array([.object(["resource": .object(observation)]), study])], checkedTypes: types
            )
        }
        #expect(verified(observation))
        #expect(!verified(observation, types: ["Observation"]))
        #expect(!verified(observation, types: ["Observation", "researchStudy"]))
        for field in ["id", "_id", "language", "_language", "_meta", "implicitRules", "_implicitRules", "modifierExtension"] {
            var changed = observation
            changed[field] = .null
            #expect(!verified(changed))
        }
        for value in [
            LosslessJSONValue.object(["profile": profiles, "tag": .array([])]),
            .object(["profile": profiles, "_profile": .array([.null])]),
            .object(["profile": .array([.string("not an absolute canonical")])]),
            .object(["profile": .array([.null])]),
            .null
        ] {
            var changed = observation
            changed["meta"] = value
            #expect(!verified(changed))
        }
    }

    @Test
    func literalRootReferenceRequiresVerifiedRuleAndNoPrimitiveMetadata() {
        let rootChecks = GeneratedProfileValidation.exchangePrimitiveReferences.filter { $0.member != "fullUrl" }
        #expect(rootChecks.map { $0.reference.id } == [4211, 4213, 4214])
        for check in rootChecks {
            let rule = ProfileRuleIdentity(id: check.ruleID, fingerprint: "fixture")
            let value = LosslessJSONValue.string(check.member == "type" ? "collection" : "2026-08-17T23:30:00Z")
            let finding = BundleRuleEvidence.Finding(rule: rule, status: .verified, entryIndices: [])
            let unresolved = BundleRuleEvidence.Finding(rule: rule, status: .unresolved, entryIndices: [])
            #expect(check.established(in: [check.member: value], findings: [finding]))
            #expect(!check.established(in: [check.member: value, "_" + check.member: .object([:])], findings: [finding]))
            #expect(!check.established(in: [check.member: value], findings: [unresolved]))
            #expect(!check.established(in: [check.member: value], findings: []))
        }
    }

    @Test
    func entryURIReferenceRequiresByteIdenticalCheckedURLsInEveryEntry() throws {
        let check = try #require(GeneratedProfileValidation.exchangePrimitiveReferences.first { $0.reference.id == 4162 })
        let uri = "urn:uuid:5df74279-47e1-5538-810e-cf33469c5a4d"
        let entry = LosslessJSONValue.object(["fullUrl": .string(uri)])
        let metadata = LosslessJSONValue.object(["fullUrl": .string(uri), "_fullUrl": .object(["id": .string("meta")])])
        let finding = BundleRuleEvidence.Finding(
            rule: .init(id: check.ruleID, fingerprint: "fixture"),
            status: .verified,
            entryIndices: [0]
        )
        #expect(check.established(in: ["entry": .array([entry])], findings: [finding], checkedEntryURLs: [uri]))
        #expect(!check.established(in: ["entry": .array([entry])], findings: [finding], checkedEntryURLs: [uri.uppercased()]))
        #expect(!check.established(in: ["entry": .array([entry, metadata])], findings: [finding], checkedEntryURLs: [uri, uri]))
        #expect(!check.established(in: ["entry": .array([entry])], findings: [finding], checkedEntryURLs: []))
        #expect(!check.established(in: ["entry": .array([.object([:])])], findings: [finding], checkedEntryURLs: [uri]))
        #expect(!check.established(in: ["entry": .array([entry])], findings: [finding], checkedEntryURLs: [nil]))
        // Lexical URI evidence leaves the independent modifier obligation unresolved.
        let modifier = LosslessJSONValue.object([
            "fullUrl": .string(uri),
            "modifierExtension": .array([.object(["url": .string("https://example.org/modifier"), "valueBoolean": .boolean(true)])])
        ])
        #expect(check.established(in: ["entry": .array([entry, modifier])], findings: [finding], checkedEntryURLs: [uri, uri]))
    }

    @Test
    func extensionOnlyProfileOccurrenceCannotEstablishExactHostClaim() throws {
        let record = try record()
        let input = try mutate(record.json) { root in
            var entries = try #require(root["entry"] as? [[String: Any]])
            let index = try #require(entries.firstIndex { entry in
                let resource = entry["resource"] as? [String: Any]
                let meta = resource?["meta"] as? [String: Any]
                return (meta?["profile"] as? [String]) == ["https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device"]
            })
            var host = try #require(entries[index]["resource"] as? [String: Any])
            var meta = try #require(host["meta"] as? [String: Any])
            let claim = try #require((meta["profile"] as? [String])?.first)
            meta["profile"] = [claim, NSNull()] as [Any]
            meta["_profile"] = [
                NSNull(), ["extension": [["url": "https://example.org/fhir/StructureDefinition/extra-profile", "valueString": "additional"]]]
            ] as [Any]
            host["meta"] = meta
            entries[index]["resource"] = host
            root["entry"] = entries
        }
        // Compacting typed primitive values still exposes one canonical, while two written occurrences exist.
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let evaluated = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(evaluated.evidence)
        let finding = try #require(evidence.bundle.findings.first { $0.rule.id == 16706 })
        #expect(finding.status == .unresolved)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16708 }?.status == .verified)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16696 }?.status == .verified)
        #expect(evaluated.result == WearableProfileValidator.validate(graph: graph))
        #expect(evaluated.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(!evidence.complete)
    }

    @Test(arguments: ["Provenance", "Device"])
    func urlMetadataCannotHideDuplicateWrittenEntryKeys(resourceType: String) throws {
        let record = try record()
        let input = try mutate(record.json) { root in
            var entries = try #require(root["entry"] as? [[String: Any]])
            let index = try #require(entries.firstIndex {
                ($0["resource"] as? [String: Any])?["resourceType"] as? String == resourceType
            })
            var extensions = try #require(entries[index]["extension"] as? [[String: Any]])
            let original = try #require(extensions.first {
                $0["url"] as? String == "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
            })
            var duplicate = original
            duplicate["_url"] = ["id": "duplicate-key-url"]
            extensions.append(duplicate)
            entries[index]["extension"] = extensions
            root["entry"] = entries
        }
        // The typed URL primitive has different metadata; FHIRPath selects the same URL value twice.
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let evaluated = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(evaluated.evidence)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16696 }?.status == .unresolved)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16700 }?.status == (resourceType == "Provenance" ? .unresolved : .verified))
        #expect(evidence.bundle.findings.first { $0.rule.id == 16695 }?.status == .verified)
        #expect(evaluated.result == WearableProfileValidator.validate(graph: graph))
        #expect(evaluated.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
        #expect(!evidence.complete)
    }

    @Test
    func graphRejectionCannotAcquireBundleProof() throws {
        let record = try record()
        let invalid = try Fixtures.json(of: record, changing: "Provenance") { resource in
            resource["target"] = [["reference": "urn:uuid:00000000-0000-5000-8000-000000000000"]]
        }
        #expect(throws: ExchangeGraphError.self) {
            try ExchangeGraph(validating: invalid, kind: .active)
        }
        let retraction = try ExchangeGraph(validating: Fixtures.retraction().json, kind: .retraction)
        let result = WearableProfileValidator.validateWithBundleRuleEvidence(graph: retraction)
        #expect(result.evidence == nil)
        #expect(result.result.diagnostics.contains { $0.code == "profile.graph-coverage" })
    }

    @Test
    func admittedBodyHeightOutputRemainsUnsupportedForTargetProof() throws {
        let assembler = try Fixtures.assembler()
        var observation = Observation(
            code: CodeableConcept(coding: [Coding(code: "8302-2", system: "http://loinc.org")]),
            status: FHIRPrimitive(.final)
        )
        observation.meta = Meta(profile: [Profile.groveMobileBodyHeight])
        observation.effective = .dateTime(FHIRPrimitive(DateTime("2026-08-20T08:30:00Z")))
        observation.category = [
            CodeableConcept(coding: [Coding(code: "vital-signs", system: "http://terminology.hl7.org/CodeSystem/observation-category")])
        ]
        observation.value = .quantity(Quantity(code: "cm", system: Canonicals.ucum, unit: "cm", value: FHIRPrimitive(FHIRDecimal(170))))
        let draft = ExchangeRecordDraft(
            instant: Fixtures.instant,
            sourceRecord: try assembler.envelope.scope.sourceRecord(sourceType: "body-height", nativeRecordID: "height-1"),
            outputs: [ExchangeOutputDraft(role: "primary", resource: .observation(observation))]
        )
        let bytes = try assembler.assemble(draft).record.json
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let result = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(result.evidence)
        #expect(result.result.outcome == .indeterminate)
        #expect(evidence.bundle.findings.first { $0.rule.id == 16704 }?.status == .verified)
        let conversion = try #require(evidence.provenances.first)
        #expect(conversion.targets.contains { $0.location == "Provenance.target[0]" && $0.status == .unsupported && $0.entryIndex != nil })
        #expect(result.result.diagnostics.contains { $0.code == "profile.unsupported-claim" })
        #expect(result.result.diagnostics.contains { $0.code == "profile.provenance-target-coverage" })
        #expect(!evidence.complete)
    }

    @Test(arguments: [false, true])
    func targetStatusesUseExactOriginalEntries(unsupportedNote: Bool) throws {
        let record = try unsupportedNote ? self.record() : Fixtures.record()
        let input = try Fixtures.json(of: record, changing: "Observation") { resource in
            if unsupportedNote {
                resource["note"] = [["text": "Additional annotation"]]
            }
        }
        let graph = try ExchangeGraph(validating: input, kind: .active)
        let entries = try #require(graph.bundle.entry)
        let original = try LosslessJSONValue(parsing: input)
        guard case .object(let root) = original, case .array(let raw)? = root["entry"] else {
            Issue.record("Expected the exact entry array")
            return
        }
        let references = ExchangeGraph.ReferenceResolutionContext(entries: entries)
        let proofs = GraphTargetProfileProofs(graph: graph, rawEntries: raw, requiredCodeSets: [:], references: references)
        let observation = try #require(entries.firstIndex {
            if case .observation? = $0.resource {
                return true
            }
            return false
        })
        let device = try #require(entries.firstIndex {
            if case .device? = $0.resource {
                return true
            }
            return false
        })
        let observationURL = try #require(entries[observation].fullUrl?.value?.url.absoluteString)
        let deviceURL = try #require(entries[device].fullUrl?.value?.url.absoluteString)
        let absent = "urn:uuid:00000000-0000-5000-8000-000000000000"
        let expected = ["http://hl7.org/fhir/StructureDefinition/Observation"]
        func target(_ literal: String, written: String) -> BundleRuleEvidence.Target {
            proofs.target(literal: literal, written: written, type: .observation, profiles: expected, location: "Provenance.target[0]")
        }
        #expect(target(absent, written: absent).status == .missing)
        #expect(target(observationURL, written: deviceURL).status == .mismatched)
        let unsupported = target(deviceURL, written: deviceURL)
        #expect(unsupported.status == .unsupported)
        #expect(unsupported.entryIndex == device)
        let actual = target(observationURL, written: observationURL)
        #expect(actual.status == (unsupportedNote ? .unresolved : .invalid))
        #expect(actual.entryIndex == observation)
        let inspection = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspection.evidence)
        #expect(evidence.provenances.count == 1)
        #expect(evidence.provenances.first?.targets.contains(actual) == true)
    }
}


extension BundleRuleEvidenceTests {
    private func originalOccurrenceProofs(
        _ graph: ExchangeGraph, conversion: BundleRuleEvidence.ProvenanceEvidence, identity: [String]
    ) throws -> BundleRuleEvidence.ActiveConversionProofs {
        let index = conversion.entryIndex
        let entries = try #require(LosslessJSONValue(parsing: graph.json).object?["entry"]?.array)
        let typedEntries = try #require(graph.bundle.entry)
        try #require(entries.indices.contains(index) && typedEntries.indices.contains(index))
        let root = try #require(entries[index].object?["resource"]?.object)
        guard case .provenance(let typed)? = typedEntries[index].resource else {
            throw ExchangeGraphError.invalidEntries("Expected Provenance at the original entry")
        }
        let base = try #require(StructuralRuleEvaluator.evaluate(.object(root), profileIdentity: identity))
        let populated = ConversionProvenanceValidation.addPopulatedBounds(in: root, to: base)
        let source = try #require(ConversionProvenanceValidation.LogicalSource.prove(root, typed: typed, structure: populated))
        let entry = try #require(entries[index].object)
        let version = ConversionProvenanceValidation.RecordVersionExtension.prove(in: entry, structure: populated)
        let activity = ConversionProvenanceValidation.activityProof(in: root, typed: typed, structure: populated)
        let rootAgent = GeneratedProfileValidation.activeConversionRootAgentBindings[identity].flatMap { plan in
            conversion.requiredBindings.flatMap { plan.prove(in: root, typed: typed, structure: populated, bindings: $0) }
        }
        let time = GeneratedProfileValidation.activeConversionTimeReferences[identity]?.classify(root, structure: populated)
        return .init(source: source, version: version, activity: activity, rootAgent: rootAgent, time: time?.proof)
    }

    @Test
    func reconcilesActiveProvenanceWithoutClosingTargetProfiles() throws {
        let graph = try ExchangeGraph(validating: record().json, kind: .active)
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let evidence = try #require(inspected.evidence)
        let conversion = try #require(evidence.provenances.first)
        let profile = try #require(conversion.profile)
        let structure = try #require(conversion.structure)
        let bindings = try #require(conversion.requiredBindings)
        let coverage = try #require(conversion.activeCoverage)
        let expectedReferences = try #require(GeneratedProfileValidation.activeConversionReferenceIDs[profile.identity])
        let referencedIDs = conversion.referenceObligations.flatMap { $0.references.map(\.id) }
        #expect(!referencedIDs.isEmpty)
        #expect(Set(referencedIDs).isSubset(of: coverage.unresolvedReferenceIDs))
        let absentIDs = Set(profile.inapplicableReferences.map(\.id))
        #expect(!absentIDs.isEmpty)
        let accountedIDs = absentIDs.union(profile.verifiedReferences.map(\.id))
        #expect(coverage.unresolvedReferenceIDs == expectedReferences.filter { !accountedIDs.contains($0) })
        #expect(coverage.executedRuleIDs.contains(1478))
        #expect(coverage.unresolvedRuleIDs.contains(16640))
        let partition = coverage.executedRuleIDs + coverage.notApplicableRuleIDs + coverage.unresolvedRuleIDs
            + coverage.annotationRuleIDs + coverage.actorPolicyRuleIDs
        let application = try #require(GeneratedProfileValidation.activeConversionApplications.first { $0.identity == profile.identity })
        #expect(partition.sorted() == application.effectiveRuleIDs.sorted())
        #expect(inspected.result == WearableProfileValidator.validate(graph: graph))
        #expect(inspected.result.outcome == .indeterminate)
        #expect(!evidence.complete)

        let duplicate = BundleRuleEvidence.Finding(
            rule: .init(id: 1478, fingerprint: "inconsistent"), status: .verified, entryIndices: [conversion.entryIndex]
        )
        let annotationID = 1480
        try #require(coverage.annotationRuleIDs.contains(annotationID))
        let pending = RequiredBindingProfileEvidence(
            identity: bindings.identity,
            inventorySHA256: bindings.inventorySHA256,
            findings: bindings.findings,
            unresolvedRuleIDs: bindings.unresolvedRuleIDs + [annotationID],
            notApplicableRuleIDs: bindings.notApplicableRuleIDs,
            choiceApplicability: bindings.choiceApplicability
        )
        let conflicting = BundleRuleEvidence.Profile(
            identity: profile.identity,
            effectiveRuleCount: profile.effectiveRuleCount,
            effectiveReferenceCount: profile.effectiveReferenceCount,
            findings: profile.findings + [duplicate],
            inapplicableReferences: profile.inapplicableReferences,
            verifiedReferences: profile.verifiedReferences
        )
        let proofs = try originalOccurrenceProofs(graph, conversion: conversion, identity: profile.identity)
        let reconciled = try #require(BundleRuleEvidence.reconcileActiveProvenance(
            profile: conflicting, structure: structure, bindings: pending, proofs: proofs
        ))
        #expect(!reconciled.executedRuleIDs.contains(1478))
        #expect(reconciled.unresolvedRuleIDs.contains(1478))
        #expect(!reconciled.annotationRuleIDs.contains(annotationID))
        #expect(reconciled.unresolvedRuleIDs.contains(annotationID))
    }

    @Test
    func foreignGraphFingerprintLeavesSolitaryRuleUnresolved() throws {
        let graph = try ExchangeGraph(validating: record().json, kind: .active)
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let conversion = try #require(inspected.evidence?.provenances.first)
        let profile = try #require(conversion.profile)
        let structure = try #require(conversion.structure)
        let bindings = try #require(conversion.requiredBindings)
        let coverage = try #require(conversion.activeCoverage)
        let original = try #require(profile.findings.first { $0.rule.id == 1478 })
        #expect(original.status == .verified)
        #expect(coverage.verifiedRuleIDs.contains(original.rule.id))
        #expect(!structure.findings.contains { $0.rule.id == original.rule.id })
        #expect(!structure.invariantFindings.contains { $0.rule.id == original.rule.id })
        #expect(!bindings.findings.contains { $0.ruleID == original.rule.id })
        let foreignFingerprint = try #require(GeneratedProfileValidation.exchangeEnvelopeFingerprints[16711])
        #expect(foreignFingerprint != original.rule.fingerprint)
        let replacement = BundleRuleEvidence.Finding(
            rule: .init(id: original.rule.id, fingerprint: foreignFingerprint),
            status: original.status,
            entryIndices: original.entryIndices
        )
        let altered = BundleRuleEvidence.Profile(
            identity: profile.identity,
            effectiveRuleCount: profile.effectiveRuleCount,
            effectiveReferenceCount: profile.effectiveReferenceCount,
            findings: profile.findings.filter { $0.rule.id != original.rule.id } + [replacement],
            inapplicableReferences: profile.inapplicableReferences,
            verifiedReferences: profile.verifiedReferences
        )
        let proofs = try originalOccurrenceProofs(graph, conversion: conversion, identity: profile.identity)
        let reconciled = try #require(BundleRuleEvidence.reconcileActiveProvenance(
            profile: altered, structure: structure, bindings: bindings, proofs: proofs
        ))
        #expect(!reconciled.executedRuleIDs.contains(original.rule.id))
        #expect(reconciled.unresolvedRuleIDs.contains(original.rule.id))
    }

    @Test
    func unknownProvenanceEntryModifierWithholdsActiveCoverage() throws {
        let altered = try mutate(record().json) { root in
            var entries = try #require(root["entry"] as? [[String: Any]])
            let index = try #require(entries.firstIndex {
                ($0["resource"] as? [String: Any])?["resourceType"] as? String == "Provenance"
            })
            entries[index]["modifierExtension"] = [["url": "https://example.org/unknown", "valueBoolean": true]]
            root["entry"] = entries
        }
        let graph = try ExchangeGraph(validating: altered, kind: .active)
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let conversion = try #require(inspected.evidence?.provenances.first)
        #expect(conversion.activeCoverage == nil)
        #expect(inspected.result == WearableProfileValidator.validate(graph: graph))
    }

    @Test
    func rejectsAssemblerWhoReferenceClassifiedAsAbsent() throws {
        let graph = try ExchangeGraph(validating: record().json, kind: .active)
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let conversion = try #require(inspected.evidence?.provenances.first)
        let profile = try #require(conversion.profile)
        let structure = try #require(conversion.structure)
        let bindings = try #require(conversion.requiredBindings)
        let coverage = try #require(conversion.activeCoverage)
        let assembler = try #require(conversion.referenceObligations.first { $0.element == "Provenance.agent:assembler.who" })
        let target = try #require(assembler.references.first { $0.id == 396 })
        try #require(coverage.unresolvedReferenceIDs.contains(target.id))
        let altered = BundleRuleEvidence.Profile(
            identity: profile.identity,
            effectiveRuleCount: profile.effectiveRuleCount,
            effectiveReferenceCount: profile.effectiveReferenceCount,
            findings: profile.findings,
            inapplicableReferences: profile.inapplicableReferences + [target],
            verifiedReferences: profile.verifiedReferences
        )
        let proofs = try originalOccurrenceProofs(graph, conversion: conversion, identity: profile.identity)
        #expect(BundleRuleEvidence.reconcileActiveProvenance(profile: altered, structure: structure, bindings: bindings, proofs: proofs) == nil)
    }

    @Test
    func rejectsAbsentReferenceBorrowedFromAnotherConversionProfile() throws {
        let graph = try ExchangeGraph(validating: record().json, kind: .active)
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let conversion = try #require(inspected.evidence?.provenances.first)
        let profile = try #require(conversion.profile)
        let structure = try #require(conversion.structure)
        let bindings = try #require(conversion.requiredBindings)
        _ = try #require(conversion.activeCoverage)
        let original = try #require(profile.inapplicableReferences.first { $0.id == 361 })
        let foreign = try #require(GeneratedProfileValidation.activeConversionReferenceAbsenceGroups
            .filter { $0.key != profile.identity }
            .values.flatMap { $0.flatMap(\.references) }
            .first { $0.id == original.id && $0.fingerprint != original.fingerprint })
        #expect(foreign.canonical == original.canonical)
        #expect(foreign.resolution == original.resolution)
        let altered = BundleRuleEvidence.Profile(
            identity: profile.identity,
            effectiveRuleCount: profile.effectiveRuleCount,
            effectiveReferenceCount: profile.effectiveReferenceCount,
            findings: profile.findings,
            inapplicableReferences: profile.inapplicableReferences.map { $0.id == original.id ? foreign : $0 },
            verifiedReferences: profile.verifiedReferences
        )
        let proofs = try originalOccurrenceProofs(graph, conversion: conversion, identity: profile.identity)
        #expect(BundleRuleEvidence.reconcileActiveProvenance(profile: altered, structure: structure, bindings: bindings, proofs: proofs) == nil)
    }

    @Test
    func rejectsBindingEvidenceFromTheWrongConversionScope() throws {
        let graph = try ExchangeGraph(validating: record().json, kind: .active)
        let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
        let conversion = try #require(inspected.evidence?.provenances.first)
        let profile = try #require(conversion.profile)
        let structure = try #require(conversion.structure)
        let bindings = try #require(conversion.requiredBindings)
        let foreign = try #require(GeneratedProfileValidation.activeConversionApplications.first {
            $0.identity != profile.identity && $0.effectiveCount == profile.effectiveRuleCount
        })
        let wrongScope = RequiredBindingProfileEvidence(
            identity: foreign.identity,
            inventorySHA256: bindings.inventorySHA256,
            findings: bindings.findings,
            unresolvedRuleIDs: bindings.unresolvedRuleIDs,
            notApplicableRuleIDs: bindings.notApplicableRuleIDs,
            choiceApplicability: bindings.choiceApplicability
        )
        let proofs = try originalOccurrenceProofs(graph, conversion: conversion, identity: profile.identity)
        #expect(BundleRuleEvidence.reconcileActiveProvenance(profile: profile, structure: structure, bindings: wrongScope, proofs: proofs) == nil)
    }
}


extension BundleRuleEvidenceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"] != nil))
    func assemblerDeviceRequiresOriginalRootEdge() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("healthkit-retained.json"))
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let entries = try #require(graph.bundle.entry)
        let raw = try #require(LosslessJSONValue(parsing: bytes).object?["entry"]?.array)
        try #require(entries.count == 10 && raw.count == 10)
        let typed = try #require(entries[9].resource?.get() as? Provenance)
        let proofs = GraphTargetProfileProofs(
            graph: graph, rawEntries: raw, requiredCodeSets: [:], references: .init(entries: entries), recordingTargets: true
        )
        #expect(!proofs.hasSoleAssemblerDevice(at: 9, entry: raw[9], typed: typed))
        let result = try #require(proofs.result(at: 9))
        let targets = try #require(proofs.provenanceTargets[9])
        #expect(targets.contains { $0.location == "Provenance.agent[0].who" && $0.entryIndex == 6 && $0.status == .verified })
        #expect(targets.contains { $0.location == "Provenance.entity[0].agent[0].who" && $0.entryIndex == 8 && $0.status == .verified })
        #expect(proofs.hasSoleAssemblerDevice(at: 9, entry: raw[9], typed: typed))
        #expect(!proofs.hasSoleAssemblerDevice(at: 8, entry: raw[9], typed: typed))

        var root = try #require(raw[9].object?["resource"]?.object)
        let assembler = try #require(root["agent"]?.array?.first)
        var agent = try #require(assembler.object)
        let other = try #require(raw[8].object?["fullUrl"])
        agent["who"] = .object(["reference": other])
        root["agent"] = .array([.object(agent)])
        let wrong = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(root).canonicalBytes())
        #expect(!proofs.hasSoleAssemblerDevice(at: 9, entry: raw[9], typed: wrong))
        agent["type"] = .object(["coding": .array([.object(["system": .string("https://example.org/roles"), "code": .string("unknown")])])])
        root["agent"] = .array([assembler, .object(agent)])
        let extra = try JSONDecoder().decode(Provenance.self, from: LosslessJSONValue.object(root).canonicalBytes())
        var entry = try #require(raw[9].object)
        entry["resource"] = .object(root)
        let spliced = BundleRuleEvidence.Recorder.provenance(
            index: 9, context: (.object(entry), true), root: root, result: result, targetProofs: proofs, typed: extra
        )
        let remaining = try #require(spliced.activeCoverage)
        #expect(Set(376...380).isSubset(of: remaining.unresolvedReferenceIDs))

        let foreignIndex = GraphTargetProfileProofs(
            graph: graph, rawEntries: raw, requiredCodeSets: [:], references: .init(entries: entries + [entries[6]]), recordingTargets: true
        )
        _ = try #require(foreignIndex.result(at: 9))
        #expect(foreignIndex.provenanceTargets[9] == targets)
        #expect(foreignIndex.hasSoleAssemblerDevice(at: 9, entry: raw[9], typed: typed))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"] != nil))
    func assemblerEvidenceCannotCrossGraphsWithIdenticalProvenance() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("healthkit-retained.json"))
        let original = try ExchangeGraph(validating: bytes, kind: .active)
        let entries = try #require(original.bundle.entry)
        var root = try #require(LosslessJSONValue(parsing: bytes).object)
        let originalEntries = try #require(root["entry"]?.array)
        var rawEntries = originalEntries
        let proofs = GraphTargetProfileProofs(
            graph: original, rawEntries: rawEntries, requiredCodeSets: [:], references: .init(entries: entries), recordingTargets: true
        )
        let result = try #require(proofs.result(at: 9))
        #expect(proofs.provenanceTargets[9]?.contains { $0.location == "Provenance.agent[0].who" && $0.status == .verified } == true)
        var device = try #require(rawEntries[6].object)
        var resource = try #require(device["resource"]?.object)
        resource["manufacturer"] = .string("Different synthetic manufacturer")
        device["resource"] = .object(resource)
        rawEntries[6] = .object(device)
        root["entry"] = .array(rawEntries)
        let other = try ExchangeGraph(validating: LosslessJSONValue.object(root).canonicalBytes(), kind: .active)
        var recorder = try #require(BundleRuleEvidence.Recorder(graph: other, root: root, targetProofs: proofs))
        recorder.observe(index: 9, written: rawEntries[9], result: result)
        let evidence = try #require(recorder.finish().provenances.first)
        #expect(evidence.targets.isEmpty)
        let coverage = try #require(evidence.activeCoverage)
        #expect(Set(376...380).isSubset(of: coverage.unresolvedReferenceIDs))

        let mismatchedProofs = GraphTargetProfileProofs(
            graph: other, rawEntries: originalEntries, requiredCodeSets: [:], references: .init(entries: entries), recordingTargets: true
        )
        _ = mismatchedProofs.result(at: 9)
        #expect(!mismatchedProofs.recordsTargets(for: other))
        #expect(mismatchedProofs.provenanceTargets.isEmpty)
    }

    private func checkDeviceAlternativeClaims(
        _ graph: ExchangeGraph, conversion: BundleRuleEvidence.ProvenanceEvidence, profile: BundleRuleEvidence.Profile
    ) throws {
        let structure = try #require(conversion.structure)
        let bindings = try #require(conversion.requiredBindings)
        let proofs = try originalOccurrenceProofs(graph, conversion: conversion, identity: profile.identity)
        let plan = try #require(GeneratedProfileValidation.activeConversionRootAgentBindings[profile.identity])
        let foreign = try #require(GeneratedProfileValidation.activeConversionRootAgentBindings.first { $0.key != profile.identity }?.value)
        let absent = profile.inapplicableReferences.filter { !(376...380).contains($0.id) }
        func reconcile(_ claims: [BundleRuleEvidence.ReferenceObligation.Reference]) -> BundleRuleEvidence.ProfileCoverage? {
            let altered = BundleRuleEvidence.Profile(
                identity: profile.identity,
                effectiveRuleCount: profile.effectiveRuleCount,
                effectiveReferenceCount: profile.effectiveReferenceCount,
                findings: profile.findings,
                inapplicableReferences: (absent + claims).sorted { $0.id < $1.id },
                verifiedReferences: profile.verifiedReferences
            )
            return BundleRuleEvidence.reconcileActiveProvenance(profile: altered, structure: structure, bindings: bindings, proofs: proofs)
        }
        // Original occurrence proofs alone carry no graph-owned target evidence.
        let baseline = try #require(reconcile([]))
        let coverage = try #require(conversion.activeCoverage)
        #expect(baseline.unresolvedReferenceIDs.filter { !(376...380).contains($0) } == coverage.unresolvedReferenceIDs)
        #expect(reconcile(plan.nonDeviceTargets) == nil)
        #expect(reconcile(Array(plan.nonDeviceTargets.dropLast())) == nil)
        var spliced = plan.nonDeviceTargets
        spliced[0] = foreign.nonDeviceTargets[0]
        #expect(reconcile(spliced) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"] != nil))
    func exactProducerProvenanceReferenceAbsencePreservesFallback() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_EXACT_WEARABLE_CORPUS"])
        let cases = [("healthkit-retained.json", 25), ("withings-serving-heart-rate.json", 15), ("withings-serving-blood-pressure.json", 15)]
        let entityReferenceIDs: Set = [431, 432, 437, 438, 440, 441, 442, 443, 447, 448, 451, 452]
        let snapshotAnnotations: Set = [
            1480, 1488, 1515, 1523, 1536, 1542, 1548, 1571, 1578, 1603, 1614,
            1624, 1648, 1661, 1672, 1696, 1703, 1732, 1757, 1764, 1772, 1794
        ]
        let previousReferenceIDs: Set = [
            361, 362, 363, 364, 365, 366, 367, 368, 369, 370, 371, 382, 383, 384, 385, 386, 387,
            388, 389, 390, 391, 392, 397, 456, 457, 458, 459, 460, 462, 465, 467, 469, 473
        ]
        for (filename, unresolvedCount) in cases {
            let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(filename))
            let graph = try ExchangeGraph(validating: bytes, kind: .active)
            let inspected = WearableProfileValidator.validateWithBundleRuleEvidence(graph: graph)
            let conversion = try #require(inspected.evidence?.provenances.first)
            let profile = try #require(conversion.profile)
            let coverage = try #require(conversion.activeCoverage)
            try checkDeviceAlternativeClaims(graph, conversion: conversion, profile: profile)
            let expectedInapplicable = previousReferenceIDs.union(entityReferenceIDs).union([463]).union(376...380)
            #expect(profile.inapplicableReferences.count == expectedInapplicable.count, "\(filename)")
            #expect(Set(profile.inapplicableReferences.map(\.id)) == expectedInapplicable, "\(filename)")
            #expect(profile.verifiedReferences.map(\.id) == [359, 360, 372, 373, 374, 381, 393, 394, 395, 433, 434, 435, 439, 444, 446, 449, 453, 454, 464, 468], "\(filename)")
            #expect(Set([1546, 1552]).isSubset(of: coverage.verifiedRuleIDs), "\(filename)")
            #expect(coverage.unresolvedReferenceIDs.count == unresolvedCount, "\(filename)")
            #expect(snapshotAnnotations.isSubset(of: coverage.annotationRuleIDs), "\(filename)")
            #expect(snapshotAnnotations.isDisjoint(with: coverage.executedRuleIDs), "\(filename)")
            #expect(coverage.unresolvedRuleIDs.contains(1750), "\(filename)")
            let targets = Set(conversion.referenceObligations.flatMap { $0.references.map(\.id) })
            #expect(!targets.isEmpty && targets.isSubset(of: coverage.unresolvedReferenceIDs))
            #expect(inspected.result == WearableProfileValidator.validate(graph: graph))
            #expect(inspected.result.outcome == .indeterminate)
            #expect(inspected.evidence?.complete == false && !WearableProfileValidator.admissionQualified)
        }
    }

    @Test
    func provenanceRoleReferencesRequireTheBoundOriginalOccurrence() throws {
        let applications = GeneratedProfileValidation.activeConversionApplications
        let identity = try #require(applications.first?.identity)
        let other = try #require(applications.last?.identity)
        let role = try #require(GeneratedProfileValidation.activeConversionRoleReferences[identity])
        func evidence(_ entities: [LosslessJSONValue], identity: [String]) -> RequiredBindingProfileEvidence? {
            RequiredBindingEvaluator.evaluate(
                .object(["resourceType": .string("Provenance"), "entity": .array(entities)]),
                profileIdentity: identity
            )
        }

        let original: LosslessJSONValue = .object(["role": .string("source")])
        let shadowed: LosslessJSONValue = .object(["role": .string("source"), "_role": .object([:])])
        let unknown: LosslessJSONValue = .object(["role": .string("not-a-role")])
        let bound = evidence([original], identity: identity)
        let refs = role.verified(by: bound, identity: identity)
        #expect(refs == [role.binding, role.datatype])
        for entities: [LosslessJSONValue] in [[], [shadowed], [unknown], [original, .null], [original, original]] {
            #expect(role.verified(by: evidence(entities, identity: identity), identity: identity).isEmpty)
        }
        #expect(role.verified(by: evidence([original], identity: other), identity: identity).isEmpty)
        let time = try #require(GeneratedProfileValidation.activeConversionTimeReferences[identity])
        let profile = try #require(BundleRuleAttributionCatalog.profile(canonical: identity[1]))
        let incomplete = BundleRuleEvidence.Profile(
            identity: profile.identity,
            effectiveRuleCount: profile.effectiveRuleCount,
            effectiveReferenceCount: profile.effectiveReferenceCount,
            findings: [],
            verifiedReferences: [role.binding]
        )
        #expect(!time.containsOnlyEligibleReferences(incomplete, verifiedAdditional: refs))
    }

    @Test
    func provenanceRoleReferencesRejectInconsistentBindingEvidence() throws {
        let identity = try #require(GeneratedProfileValidation.activeConversionApplications.first?.identity)
        let role = try #require(GeneratedProfileValidation.activeConversionRoleReferences[identity])
        func references(
            fingerprint: String, tableIndex: Int, matching: [Int] = [], unresolved: [Int] = []
        ) -> [BundleRuleEvidence.ReferenceObligation.Reference] {
            let occurrence = RequiredBindingProfileEvidence.Occurrence(
                index: 0, membership: .member, matchingCodingIndices: matching, unresolvedCodingIndices: unresolved
            )
            let finding = RequiredBindingProfileEvidence.Finding(
                ruleID: role.rule.id, fingerprint: fingerprint, field: "entity.role", tableIndex: tableIndex, occurrences: [occurrence]
            )
            let evidence = RequiredBindingProfileEvidence(
                identity: identity,
                inventorySHA256: GeneratedProfileValidation.activeConversionCoverage,
                findings: [finding],
                unresolvedRuleIDs: [],
                notApplicableRuleIDs: [],
                choiceApplicability: []
            )
            return role.verified(by: evidence, identity: identity)
        }
        let fingerprint = role.rule.fingerprint
        let table = role.tableIndex
        #expect(references(fingerprint: fingerprint, tableIndex: table) == [role.binding, role.datatype])
        #expect(references(fingerprint: "foreign", tableIndex: table).isEmpty)
        #expect(references(fingerprint: fingerprint, tableIndex: table + 1).isEmpty)
        #expect(references(fingerprint: fingerprint, tableIndex: table, matching: [0]).isEmpty)
        #expect(references(fingerprint: fingerprint, tableIndex: table, unresolved: [0]).isEmpty)
    }

    @Test
    func provenanceTimeReferencesRequireExactUnmodifiedWrittenPrimitives() throws {
        let identity = try #require(GeneratedProfileValidation.activeConversionApplications.first?.identity)
        let time = try #require(GeneratedProfileValidation.activeConversionTimeReferences[identity])
        let original: [String: LosslessJSONValue] = [
            "recorded": .string("2027-01-15T08:01:00.123456789+02:00"),
            "occurredDateTime": .string("2027-01-15T06:01:00.123456789Z")
        ]
        let established = time.classify(original)
        #expect(established.verified == [time.recorded, time.occurredDateTime])
        #expect(established.inapplicable == [time.occurredPeriod])

        for (key, value): (String, LosslessJSONValue) in [
            ("occurredPeriod", .null), ("_occurredPeriod", .null), ("_occurredDateTime", .null),
            ("occurredString", .string("unexpected arm")), ("occurredDateTime", .string("2027-02-30T08:01:00Z")),
            ("occurredDateTime", .string("2027-01")), ("occurredDateTime", .null)
        ] {
            var altered = original
            altered[key] = value
            let result = time.classify(altered)
            #expect(result.verified == [time.recorded])
            #expect(result.inapplicable.isEmpty)
        }
        var shadowed = original
        shadowed["_recorded"] = .null
        #expect(time.classify(shadowed).verified == [time.occurredDateTime])
    }

    @Test
    func provenanceTimeReferencesRejectForeignAndUnpairedDispositions() throws {
        let applications = GeneratedProfileValidation.activeConversionApplications
        let first = try #require(applications.first)
        let other = try #require(applications.last)
        let time = try #require(GeneratedProfileValidation.activeConversionTimeReferences[first.identity])
        let foreign = try #require(GeneratedProfileValidation.activeConversionTimeReferences[other.identity])
        let profile = try #require(BundleRuleAttributionCatalog.profile(canonical: first.identity[1]))
        func eligible(
            verified: [BundleRuleEvidence.ReferenceObligation.Reference],
            absent: [BundleRuleEvidence.ReferenceObligation.Reference]
        ) -> Bool {
            time.containsOnlyEligibleReferences(.init(
                identity: profile.identity,
                effectiveRuleCount: profile.effectiveRuleCount,
                effectiveReferenceCount: profile.effectiveReferenceCount,
                findings: [],
                inapplicableReferences: absent,
                verifiedReferences: verified
            ))
        }
        #expect(eligible(verified: [time.recorded, time.occurredDateTime], absent: [time.occurredPeriod]))
        #expect(!eligible(verified: [foreign.recorded], absent: []))
        #expect(!eligible(verified: [time.occurredDateTime], absent: []))
        #expect(!eligible(verified: [], absent: [time.occurredPeriod]))
    }

    @Test
    func provenanceEntityAbsenceRequiresTheOriginalIdentifierPath() {
        func resource(
            _ identifier: LosslessJSONValue,
            whatMembers: [String: LosslessJSONValue] = [:],
            entityMembers: [String: LosslessJSONValue] = [:]
        ) -> [String: LosslessJSONValue] {
            var what = whatMembers
            what["identifier"] = identifier
            var entity = entityMembers
            entity["what"] = .object(what)
            return ["entity": .array([.object(entity)])]
        }

        let identifier: LosslessJSONValue = .object(["value": .string("source-record")])
        let root = resource(identifier)
        let scope = BundleRuleEvidence.OriginalMemberScope.entityIdentifier
        #expect(scope.isAbsent("use", in: root))
        #expect(BundleRuleEvidence.OriginalMemberScope.entityWhat.isAbsent("type", in: root))
        #expect(BundleRuleEvidence.OriginalMemberScope.entity.isAbsent("extension", in: root))
        for key in ["use", "_use"] {
            #expect(!scope.isAbsent("use", in: resource(.object(["value": .string("source-record"), key: .null]))))
        }
        for key in ["_identifier", "reference", "_reference"] {
            #expect(!scope.isAbsent("use", in: resource(identifier, whatMembers: [key: .null])))
        }
        #expect(!scope.isAbsent("use", in: resource(.null)))
        #expect(!scope.isAbsent("use", in: resource(.object(["system": .string("https://example.org/source")]))))
        for value: LosslessJSONValue in [.null, .string(""), .boolean(true)] {
            #expect(!scope.isAbsent("use", in: resource(.object(["value": value]))))
        }
        #expect(!scope.isAbsent("use", in: ["entity": .array([])]))
        #expect(!scope.isAbsent("use", in: ["entity": .array([.null])]))
        #expect(!scope.isAbsent("use", in: resource(identifier, entityMembers: ["_what": .null])))
        var repeated = root
        repeated["entity"] = .array((root["entity"]?.array ?? []) + [.null])
        #expect(!scope.isAbsent("use", in: repeated))
        repeated = root
        repeated["_entity"] = .null
        #expect(!scope.isAbsent("use", in: repeated))
    }

    @Test
    func provenanceReferenceAbsenceRequiresEveryOriginalOwner() throws {
        let identity = try #require(GeneratedProfileValidation.activeConversionApplications.first?.identity)
        let groups = try #require(GeneratedProfileValidation.activeConversionReferenceAbsenceGroups[identity])
        let onBehalfOf = try #require(groups.first { $0.scope == .agent && $0.member == "onBehalfOf" })
        let language = try #require(groups.first { $0.scope == .root && $0.member == "language" })
        let owner: LosslessJSONValue = .object(["who": .object(["reference": .string("Device/example")])])
        let nonmatching: LosslessJSONValue = .object([
            "who": .object(["reference": .string("Device/example")]),
            "type": .object(["text": .string("another role")]),
            "onBehalfOf": .object(["reference": .string("Organization/example")])
        ])
        let shadow: LosslessJSONValue = .object([
            "who": .object(["reference": .string("Device/example")]), "_onBehalfOf": .object([:])
        ])
        #expect(onBehalfOf.isAbsent(in: ["agent": .array([owner, owner])]))
        for agents: LosslessJSONValue in [
            owner, .null, .array([]), .array([owner, .null]), .array([owner, .object([:])]),
            .array([owner, shadow]), .array([owner, nonmatching])
        ] {
            #expect(!onBehalfOf.isAbsent(in: ["agent": agents]))
        }
        #expect(!onBehalfOf.isAbsent(in: [:]))
        #expect(!onBehalfOf.isAbsent(in: ["agent": .array([owner]), "_agent": .array([])]))
        for value: LosslessJSONValue in [.null, .array([]), .object([:]), .string("en")] {
            #expect(!language.isAbsent(in: ["language": value]))
            #expect(!language.isAbsent(in: ["_language": value]))
        }
    }

    @Test
    func provenanceReferenceAbsenceRequiresClosedEntryAndExactClaim() throws {
        let application = try #require(GeneratedProfileValidation.activeConversionApplications.first)
        let canonical = application.identity[1]
        let root: [String: LosslessJSONValue] = [
            "resourceType": .string("Provenance"),
            "meta": .object(["profile": .array([.string(canonical)])]),
            "agent": .array([.object(["who": .object(["reference": .string("Device/example")])])]),
            "entity": .array([.object(["what": .object(["identifier": .object(["value": .string("source-record")])])])])
        ]
        func inspect(
            _ resource: [String: LosslessJSONValue],
            entryFields: [String: LosslessJSONValue] = [:],
            hasKnownEnvelope: Bool = true
        ) -> BundleRuleEvidence.ProvenanceEvidence {
            var entry = entryFields
            entry["resource"] = .object(resource)
            return BundleRuleEvidence.Recorder.provenance(
                index: 0,
                context: (.object(entry), hasKnownEnvelope),
                root: resource,
                result: .init(errors: [], unresolved: []),
                targetProofs: nil
            )
        }
        let positive = try #require(inspect(root).profile)
        #expect(positive.inapplicableReferences.contains { $0.id == 447 })
        var roleRoot = root
        roleRoot["entity"] = .array([.object(["role": .string("source")])])
        #expect(inspect(roleRoot).profile?.verifiedReferences.map(\.id) == [433, 434])
        #expect(inspect(roleRoot, hasKnownEnvelope: false).profile?.verifiedReferences.isEmpty == true)
        #expect(inspect(roleRoot, entryFields: ["_modifierExtension": .array([])]).profile?.verifiedReferences.isEmpty == true)
        #expect(inspect(root, hasKnownEnvelope: false).profile?.inapplicableReferences.isEmpty == true)
        #expect(inspect(root, entryFields: ["_resource": .object([:])]).profile?.inapplicableReferences.isEmpty == true)
        #expect(inspect(root, entryFields: ["_modifierExtension": .array([])]).activeCoverage == nil)
        let modifier: LosslessJSONValue = .object(["url": .string("https://example.org/unknown"), "valueBoolean": .boolean(true)])
        var altered = root
        altered["agent"] = .array([.object(["modifierExtension": .array([modifier])])])
        #expect(inspect(altered).profile?.inapplicableReferences.isEmpty == true)
        altered = root
        altered["meta"] = .object(["profile": .array([.string(canonical + "|0.0.0")])])
        #expect(inspect(altered).activeCoverage == nil)
        altered["meta"] = .object(["profile": .array([.string(canonical)]), "_profile": .array([.null])])
        #expect(inspect(altered).activeCoverage == nil)

        let assembler = GeneratedProvenanceValidation.assembler
        var agentRoot = root
        let coding: LosslessJSONValue = .object(["system": .string(assembler.system), "code": .string(assembler.code)])
        let writtenAgent: LosslessJSONValue = .object([
            "type": .object(["coding": .array([coding])]),
            "who": .object(["reference": .string("Device/example")])
        ])
        agentRoot["agent"] = .array([writtenAgent])
        let proved = inspect(agentRoot)
        let profile = try #require(proved.profile)
        let structure = try #require(proved.structure)
        let bindings = try #require(proved.requiredBindings)
        let coverage = try #require(proved.activeCoverage)
        let datatypeIDs = [360, 373, 374, 381, 394, 395]
        #expect(profile.verifiedReferences.map(\.id) == datatypeIDs)
        #expect(Set([1577, 1582, 1583, 1602, 1606, 1613, 1623, 1628, 1647, 1653, 1660]).isSubset(of: coverage.verifiedRuleIDs))
        #expect(Set([1617, 1665]).isSubset(of: coverage.unresolvedRuleIDs))
        #expect(Set([372, 375, 376, 377, 378, 379, 380, 393, 396]).isSubset(of: coverage.unresolvedReferenceIDs))

        #expect(inspect(agentRoot, hasKnownEnvelope: false).profile?.verifiedReferences.isEmpty == true)
        #expect(inspect(agentRoot, entryFields: ["_resource": .object([:])]).profile?.verifiedReferences.isEmpty == true)
        #expect(inspect(agentRoot, entryFields: ["_modifierExtension": .array([])]).activeCoverage == nil)
        let foreign = try #require(GeneratedProfileValidation.activeConversionAgentShapes
            .first { $0.key != profile.identity }?.value.assemblerWho.datatype)
        let expected = try #require(profile.verifiedReferences.last)
        #expect(foreign.id == expected.id && foreign.fingerprint != expected.fingerprint)
        let missingLast = Array(profile.verifiedReferences.dropLast())
        for references in [missingLast + [foreign], missingLast, []] {
            let altered = BundleRuleEvidence.Profile(
                identity: profile.identity,
                effectiveRuleCount: profile.effectiveRuleCount,
                effectiveReferenceCount: profile.effectiveReferenceCount,
                findings: profile.findings,
                inapplicableReferences: profile.inapplicableReferences,
                verifiedReferences: references
            )
            #expect(BundleRuleEvidence.reconcileActiveProvenance(profile: altered, structure: structure, bindings: bindings, proofs: .init()) == nil)
        }
    }
}
