//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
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


struct StudyAdmissionTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_STUDY_CONTEXT_PROOF_DIR"] != nil))
    func exactProducerBundleAndStudyContextControls() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_STUDY_CONTEXT_PROOF_DIR"])
        let root = URL(fileURLWithPath: directory)
        struct Case {
            let name: String
            let digest: String
            let statusEntry: Int?
        }
        let cases: [Case] = [
            .init(name: "healthkit-retained", digest: "f394fba24dcb14c40112ccbeeb049bc83d9f667a5e076ad7395e155ccb15b854", statusEntry: nil),
            .init(name: "healthkit-researchstudy-status", digest: "3472049fccd81c1c3fd3d1f289a4bbcfbf32521ce53808464f79eddb9d19d4f3", statusEntry: 1),
            .init(name: "healthkit-plandefinition-status", digest: "2276da24b8cdb639a986b9c30a93db78953ed080b837c9b4b4de6e8e894f1d28", statusEntry: 2),
            .init(name: "healthkit-researchsubject-status", digest: "d8c43454bac3680bb4b2568c1d6295a68d4ac7628284737968ba88910c3b594b", statusEntry: 3),
            .init(name: "healthkit-researchstudy-protocol", digest: "23334105961731f4128c31aed48cd3eeb5c406f002fadd53895609c2c5257393", statusEntry: nil),
            .init(name: "healthkit-researchsubject-study", digest: "210fa1770ae8be074144abebbe3378402e1c97f17986f303e69729c865defb2c", statusEntry: nil)
        ]
        for fixture in cases {
            let bytes = try Data(contentsOf: root.appendingPathComponent(fixture.name + ".json"))
            try #require(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == fixture.digest)
            let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
            if fixture.name == "healthkit-retained" {
                #expect(result.outcome == .indeterminate)
                #expect(result.diagnostics.contains { $0.code == "profile.graph-coverage" })
                try checkRetainedCardinality(bytes)
            } else {
                if fixture.statusEntry == nil {
                    #expect(throws: ExchangeGraphError.self) {
                        try ExchangeGraph.inspectReceivedStudyContextCardinality(json: bytes)
                    }
                }
                #expect(result.outcome == .invalid, "\(fixture.name): \(result.diagnostics)")
                if let index = fixture.statusEntry {
                    #expect(result.diagnostics.contains {
                        $0.code == "profile.generated-binding" && $0.location == "Bundle.entry[\(index)].resource.status"
                    }, "\(fixture.name): \(result.diagnostics)")
                }
            }
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    private func checkRetainedCardinality(_ bytes: Data) throws {
        let expected: [(type: String, counts: [Int: Int])] = [
            ("ResearchStudy", [29914: 2, 29915: 2]),
            ("PlanDefinition", [24598: 1, 24599: 1, 29124: 1, 29125: 1]),
            ("ResearchSubject", [30155: 2, 30156: 2])
        ]
        let evidence = try ExchangeGraph.inspectReceivedStudyContextCardinality(json: bytes)
        #expect(evidence.map(\.entryIndex) == [1, 2, 3])
        let copies = [(offset: 1, datatype: 7658), (offset: 0, datatype: 7309), (offset: 1, datatype: 7703)]
        for (index, (entry, row)) in zip(evidence, expected).enumerated() {
            #expect(entry.identity == ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/" + row.type, "4.0.1"])
            #expect(entry.inventorySHA256 == GeneratedProfileValidation.studyAdmissionCoverageSHA256)
            #expect(entry.findings.map { $0.rule.id }.sorted() == row.counts.keys.sorted())
            let copy = try #require(entry.identifierCopy)
            #expect(copy.finding.entryIndices == [entry.entryIndex])
            #expect(copy.finding.resourceLocation == "identifier[\(copies[index].offset)].type")
            #expect(copy.finding.status == .verified && copy.finding.rule.id == 26427)
            #expect(copy.identifierIdentity == ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/Identifier", "4.0.1"])
            #expect(copy.bindingReference.id == 6259 && copy.containingDatatypeReference.id == copies[index].datatype)
            for finding in entry.findings {
                #expect(finding.passed && finding.occurrenceCount == row.counts[finding.rule.id])
                #expect(finding.parentIndices.isEmpty && finding.failedOccurrenceIndices.isEmpty)
            }
        }
    }

    @Test
    func studyIdentifierCopyRequiresTheExactOriginalEntryAndSoleTypedOccurrence() throws {
        let coding: LosslessJSONValue = .object([
            "system": .string(Canonicals.identifierRoleCodeSystemValue), "code": .string("context-snapshot")
        ])
        let snapshot: [String: LosslessJSONValue] = [
            "system": .string("https://example.org/context"),
            "value": .string("v0:key:1:" + String(repeating: "a", count: 43)),
            "type": .object(["coding": .array([coding])])
        ]
        let original: [String: LosslessJSONValue] = [
            "resourceType": .string("ResearchStudy"), "status": .string("active"), "identifier": .array([.object(snapshot)])
        ]
        let key: LosslessJSONValue = .object([
            "url": .string(BundleWrittenEntryChecks.entryKeyURL), "valueIdentifier": .object(snapshot)
        ])
        let entry: [String: LosslessJSONValue] = [
            "fullUrl": .string("urn:uuid:6ebccd5b-7e54-5cf7-834c-073cec12ac8d"), "resource": .object(original), "extension": .array([key])
        ]
        func evidence(_ root: [String: LosslessJSONValue], _ entry: [String: LosslessJSONValue]) -> StudyContextCardinalityEvidence? {
            StudyProfileInspection.contextCardinalityEvidence(.object(root), at: 1, checkedEntry: .object(entry))
        }

        let exact = try #require(evidence(original, entry))
        #expect(exact.identifierCopy?.finding.resourceLocation == "identifier[0].type")
        let modified = snapshot.merging(["assigner": .object(["display": .string("foreign")])]) { _, new in new }
        for fields: [String: LosslessJSONValue] in [
            ["identifier": .array([])],
            ["identifier": .array([.object(snapshot), .object(snapshot)])],
            ["identifier": .array([.object(modified)])],
            ["_identifier": .null],
            ["implicitRules": .string("https://example.org/rules")]
        ] {
            let changed = original.merging(fields) { _, new in new }
            let changedEntry = entry.merging(["resource": .object(changed)]) { _, new in new }
            #expect(evidence(changed, changedEntry)?.identifierCopy == nil)
        }
        let unrelated = original.merging(["resourceType": .string("PlanDefinition")]) { _, new in new }
        #expect(evidence(unrelated, entry)?.identifierCopy == nil)
        let foreign = snapshot.merging(["value": .string("v0:key:2:" + String(repeating: "b", count: 43))]) { _, new in new }
        for extensions: [LosslessJSONValue] in [
            [],
            [key, key],
            [.object(["url": .string(BundleWrittenEntryChecks.entryKeyURL), "valueIdentifier": .object(foreign)])],
            [.object(["url": .string(BundleWrittenEntryChecks.entryKeyURL), "valueIdentifier": .object(modified)])]
        ] {
            let changed = entry.merging(["extension": .array(extensions)]) { _, new in new }
            let fallback = try #require(evidence(original, changed))
            #expect(fallback.identifierCopy == nil)
            #expect(fallback.findings == exact.findings)
        }
    }

    @Test
    func unprovedIdentifierShapesSupplyNoPresentBounds() throws {
        let base: [String: LosslessJSONValue] = [
            "resourceType": .string("ResearchStudy"), "status": .string("active"),
            "identifier": .array([.object(["value": .string("study")])])
        ]
        let evidence = try #require(StudyProfileInspection.contextCardinalityEvidence(.object(base), at: 0))
        #expect(evidence.findings.map { $0.rule.id }.sorted() == [29914, 29915])

        var absent = base
        absent.removeValue(forKey: "identifier")
        #expect(StudyProfileInspection.contextCardinalityEvidence(.object(absent), at: 0) == nil)

        let controls: [[String: LosslessJSONValue]] = [
            ["identifier": .array([.object(["value": .string("study")]), .null])],
            ["_identifier": .null],
            ["meta": .object(["profile": .array([.string("http://hl7.org/fhir/StructureDefinition/ResearchStudy")])])],
            ["_meta": .null],
            ["identifier": .array([.object(["value": .string("study"), "modifierExtension": .null])])]
        ]
        for control in controls {
            let input = LosslessJSONValue.object(base.merging(control, uniquingKeysWith: { _, value in value }))
            #expect(StudyProfileInspection.contextCardinalityEvidence(input, at: 0) == nil)
        }
    }

    @Test(arguments: ["PlanDefinition", "ResearchStudy", "ResearchSubject"])
    func unprofiledContextUsesBaseStatusRules(_ type: String) throws {
        let missing = LosslessJSONValue.object(["resourceType": .string(type)])
        let absent = try #require(StudyProfileInspection.inspectUnprofiledContext(missing))
        #expect(absent.outcome == .invalid)
        #expect(absent.diagnostics.contains { $0.location == type + ".status" })

        let wrong = LosslessJSONValue.object(["resourceType": .string(type), "status": .string("not-a-status")])
        let invalid = try #require(StudyProfileInspection.inspectUnprofiledContext(wrong))
        #expect(invalid.outcome == .invalid)
        #expect(invalid.diagnostics.contains { $0.location == type + ".status" && $0.code == "profile.generated-binding" })
    }

    @Test(arguments: ["PlanDefinition", "ResearchStudy", "ResearchSubject"])
    func unprofiledContextRejectsVersionedContainedResource(_ type: String) throws {
        let identity = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/" + type, "4.0.1"]
        let rules = StaticDomainContainmentEvaluator.ruleIDs(for: identity)
        try #require(rules.count == 3)
        let patient = LosslessJSONValue.object([
            "resourceType": .string("Patient"), "meta": .object(["versionId": .string("1")])
        ])
        let input = LosslessJSONValue.object([
            "resourceType": .string(type), "status": .string("active"), "contained": .array([patient])
        ])
        let inspected = try #require(StudyProfileInspection.inspectUnprofiledContext(input))
        #expect(inspected.outcome == .invalid)
        #expect(inspected.diagnostics.contains {
            $0.location == type && $0.reason.contains("rule \(rules[1]) failed")
        })
        #expect(inspected.diagnostics.contains { $0.code == "profile.graph-coverage" && $0.location == type })
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func scopedBaseInspectionPreservesFallback() throws {
        let base: [String: LosslessJSONValue] = ["resourceType": .string("PlanDefinition"), "status": .string("active")]
        let incomplete = try #require(StudyProfileInspection.inspectUnprofiledContext(.object(base)))
        #expect(incomplete.outcome == .indeterminate)
        for field in ["meta", "modifierExtension", "implicitRules"] {
            let unsupported = LosslessJSONValue.object(base.merging([field: .null], uniquingKeysWith: { _, value in value }))
            #expect(StudyProfileInspection.inspectUnprofiledContext(unsupported) == nil)
        }
    }

    @Test
    func exactEffectiveSnapshotsPreserveDeferredBindings() throws {
        for mode in GeneratedProfileValidation.studyAdmissionModes {
            let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: [
                "resourceType": mode.resourceType, "meta": ["profile": [mode.direct.canonical]]
            ]))
            let result = try StudyProfileInspection.inspect(written, expectedType: mode.resourceType)
            #expect(result.selectedIdentity == mode.direct)
            #expect(result.selected)
            #expect(result.result.outcome == .invalid)
            // These are the exact required binding IDs from the pinned Study snapshots.
            let expectedBindings: [Int] = switch mode.resourceType {
            case "PlanDefinition": [24885, 24945, 24993, 25031, 25049, 25055, 25061, 25067, 25073]
            case "Task": [25262]
            default: []
            }
            #expect(result.unresolvedCrossVersionBindingRuleIDs == expectedBindings)
            #expect(result.result.diagnostics.contains { $0.code == "profile.study-cross-version-binding" } == !expectedBindings.isEmpty)
            let profile = try #require(GeneratedProfileValidation.structuralProfiles[mode.direct.inventoryKey])
            let field = try #require(profile.fields.map { GeneratedProfileValidation.structuralFields[$0] }.first { $0.name == "status" })
            let required = try #require(field.checks.first { $0.predicate == .minimum(1) })
            #expect(result.result.diagnostics.contains {
                $0.location == mode.resourceType + ".status" && $0.reason.contains("rule \(required.id) failed")
            })
        }
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func wrongProfileAndMixedClaimsStayUnresolved() throws {
        for mode in GeneratedProfileValidation.studyAdmissionModes {
            let claim = mode.direct.canonical
            for claims in [[claim, claim], [claim + "|0.10.0"], [claim, mode.base.canonical], ["https://example.org/wrong"]] {
                let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: [
                    "resourceType": mode.resourceType, "meta": ["profile": claims]
                ]))
                let result = try StudyProfileInspection.inspect(written, expectedType: mode.resourceType)
                #expect(result.selectedIdentity == nil)
                #expect(!result.selected && result.result.outcome == .indeterminate)
            }
        }
        #expect(StudyProfileInspection.prepare(
            modes: GeneratedProfileValidation.studyAdmissionModes,
            applications: GeneratedProfileValidation.studyAdmissionApplications,
            coverage: "stale"
        ) == nil)
    }

    @Test
    func collectionPurposeKeepsEntryIdentityAndSeparateLinkCoverage() throws {
        let plan = try #require(GeneratedProfileValidation.studyAdmissionModes.first { $0.resourceType == "PlanDefinition" })
        let task = try #require(GeneratedProfileValidation.studyAdmissionModes.first { $0.resourceType == "Task" })
        let data = try JSONSerialization.data(withJSONObject: [
            "resourceType": "Bundle", "type": "collection",
            "entry": [
                ["resource": ["resourceType": "PlanDefinition", "meta": ["profile": [plan.direct.canonical]]]],
                ["resource": ["resourceType": "Task", "meta": ["profile": [task.direct.canonical]]]]
            ]
        ])
        let definitions = try StudyCollectionInspection.inspect(json: data, purpose: .definitions)
        #expect(definitions.diagnostics.contains { $0.location == "Bundle.entry[0].resource.status" })
        #expect(definitions.diagnostics.contains { $0.location == "Bundle.entry[1].resource" && $0.code == "profile.unsupported-resource" })
        let delivery = try StudyCollectionInspection.inspect(json: data, purpose: .delivery)
        #expect(delivery.diagnostics.contains { $0.location == "Bundle.entry[1].resource.status" })
        #expect(delivery.diagnostics.contains { $0.location == "Bundle.entry[0].resource" && $0.code == "profile.unsupported-resource" })
        for result in [definitions, delivery] {
            #expect(result.diagnostics.contains { $0.location == "Bundle" && $0.code == "profile.graph-coverage" })
        }
    }

    @Test
    func cancellationPropagatesBeforeCollectionTraversal() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try StudyCollectionInspection.inspect(json: Data(#"{"resourceType":"Bundle","type":"collection","entry":[]}"#.utf8), purpose: .delivery)
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}
