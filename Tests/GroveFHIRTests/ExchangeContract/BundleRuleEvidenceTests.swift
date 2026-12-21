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
        let headerRules = [16783, 16786, 16787, 16788, 16789, 16790, 16792, 16793, 16795, 16839]
        let entryRules = [
            16836, 16842, 16850, 16851, 16852, 16853, 16855, 16856, 16858, 16859,
            16872, 16873, 16874, 16876, 16877, 16879, 16881, 16882, 16884
        ]
        let absentRootRules = [16716, 16728, 16742, 16748, 16757, 16782, 16810]
        let absentEntryRules = [16846, 16869, 16870] + Self.absentEntryBranchRules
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
        #expect(evidence.bundle.unmappedRuleCount == 182)
        #expect(evidence.bundle.effectiveReferenceCount == 58)
        let expectedAbsent = Array(4163...4174) + Array(4176...4208) + [4210, 4212]
        #expect(evidence.bundle.inapplicableReferences.map(\.id) == expectedAbsent)
        #expect(evidence.bundle.verifiedReferences.map(\.id) == [4162, 4211, 4213, 4214])
        #expect(evidence.bundle.unverifiedReferenceCount == 7)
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
            let requestBounds = structure.findings.filter { $0.rule.id == 16923 }
            #expect(requestBounds.map(\.parentIndices) == (0..<10).map { [$0] })
            #expect(requestBounds.allSatisfy { $0.passed && $0.occurrenceCount == 0 })
            #expect(inspection.result == WearableProfileValidator.validate(graph: graph))
            #expect(inspection.result.outcome == fixture.outcome)
            #expect(inspection.result.diagnostics.contains { $0.code == "bdl-1" && $0.location == "Bundle.total" } == collectionHasTotal)
            #expect(!evidence.complete && !WearableProfileValidator.admissionQualified)
        }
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
