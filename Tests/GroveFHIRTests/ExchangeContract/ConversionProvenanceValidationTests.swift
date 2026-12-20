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

struct ConversionProvenanceValidationTests {
    private typealias Fixtures = ExchangeRecordFixtures

    /// Isolate the profile checks using the graph's already resolved target entries.
    private func validate(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> ProfileValidationResult {
        let record = try Fixtures.record()
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let entries = try #require(graph.bundle.entry)
        var raw = try #require(Fixtures.resources(of: record).first { $0["resourceType"] as? String == "Provenance" })
        change(&raw)
        let bytes = try JSONSerialization.data(withJSONObject: raw)
        let provenance = try JSONDecoder().decode(Provenance.self, from: bytes)
        return ConversionProvenanceValidation.validate(
            provenance,
            written: try LosslessJSONValue(parsing: bytes),
            references: ExchangeGraph.ReferenceResolutionContext(entries: entries)
        )
    }

    @Test
    func ordinaryMobileConversionUsesExactRolesAndGraphTargets() throws {
        let result = try validate()
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(Set(result.diagnostics.map(\.code)) == [
            "profile.provenance-assembler-target", "profile.provenance-target-coverage"
        ])
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test(arguments: [
        ("conversion-1.a", true), (String(repeating: "a", count: 64), true),
        ("conversion\n", false), ("conversion/1", false), ("convérsion", false), (String(repeating: "a", count: 65), false)
    ])
    func optionalResourceIDUsesExactR4Grammar(value: String, valid: Bool) throws {
        let result = try validate { $0["id"] = value }
        #expect(result.outcome == (valid ? .indeterminate : .invalid))
        #expect(!result.diagnostics.contains { $0.code == "profile.element-coverage" && $0.location == "Provenance.id" })
        #expect(result.diagnostics.contains { $0.code == "profile.id" && $0.location == "Provenance.id" } == !valid)
    }

    @Test(arguments: [true, false])
    func sourceAuthorDoesNotAssumeTargetConformance(knownAuthor: Bool) throws {
        let result = try validate { root in
            var entities = root["entity"] as? [[String: Any]] ?? []
            let agent = (root["agent"] as? [[String: Any]])?.first ?? [:]
            entities[0]["agent"] = [[
                "type": ["coding": [["system": GeneratedProvenanceValidation.author.system,
                                      "code": knownAuthor ? GeneratedProvenanceValidation.author.code : "other-role"]]],
                "who": agent["who"] ?? [:]
            ]]
            root["entity"] = entities
        }
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        let expected = knownAuthor ? "profile.source-agent-target" : "profile.source-agent-coverage"
        #expect(result.diagnostics.contains { $0.code == expected })
        #expect(!result.diagnostics.contains { $0.code == "profile.element-coverage" && $0.location == "Provenance.entity[0].agent" })
    }

    @Test(arguments: ["source", "quotation", "derivation"])
    func exactSourceEntityRole(role: String) throws {
        let result = try validate { root in
            var entities = root["entity"] as? [[String: Any]] ?? []
            entities[0]["role"] = role
            root["entity"] = entities
        }
        #expect(result.outcome == (role == "source" ? .indeterminate : .invalid))
        if role != "source" {
            #expect(result.diagnostics.contains { $0.code == "profile.source-entity-role" })
        }
    }

    @Test
    func recordVersionAndActivityRequireExactShapes() throws {
        let nested = try validate { root in
            var extensions = root["extension"] as? [[String: Any]] ?? []
            extensions[0]["extension"] = [["url": "nested", "valueString": "extra"]]
            root["extension"] = extensions
        }
        #expect(nested.outcome == .invalid)
        #expect(nested.diagnostics.contains { $0.code == "profile.record-version-nesting" })

        let wrongActivity = try validate {
            $0["activity"] = ["coding": [["system": GeneratedProvenanceValidation.activity.system, "code": "Transform"]]]
        }
        #expect(wrongActivity.outcome == .invalid)
        #expect(wrongActivity.diagnostics.contains { $0.code == "profile.provenance-pattern" })
    }

    @Test
    func alternateDisplaysAndExtensionsDefer() throws {
        let result = try validate {
            $0["activity"] = [
                "coding": [
                    ["system": GeneratedProvenanceValidation.activity.system, "code": "transform", "display": "Different display"]
                ]
            ]
            $0["policy"] = ["https://example.org/policy"]
        }
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.terminology-display" })
        #expect(result.diagnostics.contains { $0.location == "Provenance.policy" })
    }

    @Test(arguments: [false, true])
    func ordinaryAdapterConversionMatchesItsActualObservation(withings: Bool) throws {
        let fixture = try Fixtures.assembler()
        let scope = fixture.envelope.scope
        let appleIdentifier: @Sendable (ApplicationDevice) -> Identifier? = { application in
            application.appleBundleIdentifier
        }
        let adapter = ExchangeAdapterContract(
            adapterID: withings ? ProviderContract.adapterID : "healthkit",
            provenanceProfile: withings ? Profile.providersConversionProvenance : Profile.healthkitConversionProvenance,
            applicationDeviceProfile: withings ? Profile.groveApplicationDevice : Profile.healthkitApplicationDevice,
            applicationIdentifier: withings ? nil : appleIdentifier
        )
        let assembler = ExchangeGraphAssembler(envelope: ExchangeEnvelope(
            scope: ExchangeEnvelope.Scope(
                adapter: adapter,
                identityScope: scope.identityScope,
                subject: scope.subject,
                repositoryScope: scope.repositoryScope
            ),
            facts: fixture.envelope.facts
        ))
        let json = withings ? WearableProfileValidatorTests.withings : WearableProfileValidatorTests.healthKit
        var observation = try JSONDecoder().decode(Observation.self, from: Data(json.utf8))
        observation.identifier = nil
        observation.subject = nil
        observation.id = nil
        let draft = ExchangeRecordDraft(
            instant: Fixtures.instant,
            sourceRecord: try adapterSourceRecord(withings: withings, scope: assembler.envelope.scope),
            outputs: [ExchangeOutputDraft(role: "primary", resource: .observation(observation))]
        )
        let record = try assembler.assemble(draft).record
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let result = WearableProfileValidator.validate(graph: graph)
        #expect(graph.json == record.json)
        #expect(result.outcome == .indeterminate)
        WearableGraphReferenceTests.expectSupportingDeferrals(result)
    }

    @Test
    func targetProfileClaimIsCheckedOnResolvedResource() throws {
        let result = try validate {
            $0["meta"] = ["profile": ["https://grovealliance.org/fhir/providers/StructureDefinition/providers-conversion-provenance"]]
        }
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.provenance-target-coverage" })
    }

    @Test(arguments: [
        ("2026-01-01T08:00:00.0002Z", "2026-01-01T08:00:00.0001Z", false),
        ("2026-01-01T08:00:00.0001Z", "2026-01-01T09:00:00.0002+01:00", true),
        ("2026-01-01T08:00:00.100Z", "2026-01-01T09:00:00.1+01:00", true),
        ("2026-01-01T08:00:00.00000000000000000000000000000000002Z",
         "2026-01-01T08:00:00.00000000000000000000000000000000001Z", false)
    ])
    func comparesExactFractionalDigits(start: String, end: String, ordered: Bool) throws {
        guard case .exact(let startInstant) = WrittenFHIRInstant.parse(start),
              case .exact(let endInstant) = WrittenFHIRInstant.parse(end) else {
            Issue.record("Expected two exact written instants")
            return
        }
        #expect((startInstant <= endInstant) == ordered)
    }

    @Test
    func occurredPeriodIsCheckedThroughGraphEntryPoint() throws {
        let record = try Fixtures.record()
        let bytes = try Fixtures.json(of: record, changing: "Provenance") { root in
            root.removeValue(forKey: "occurredDateTime")
            root["occurredPeriod"] = ["start": "2026-01-01T08:00:00.0002Z", "end": "2026-01-01T08:00:00.0001Z"]
        }
        let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains {
            $0.code == "per-1" && $0.location.hasSuffix(".resource.occurredPeriod")
        })
    }

    @Test(arguments: [
        "2026-01-01T24:00:00Z", "2026-01-01T08:00:00+14:01", "2016-12-31T23:59:60.000Z"
    ])
    func fullUncomparableProvenanceBoundsFailClosed(end: String) throws {
        let record = try Fixtures.record()
        let bytes = try Fixtures.json(of: record, changing: "Provenance") { root in
            root.removeValue(forKey: "occurredDateTime")
            root["occurredPeriod"] = ["start": "2016-12-31T23:59:59Z", "end": end]
        }
        let result = WearableProfileValidator.validate(graphJSON: bytes, kind: .active)
        #expect(result.outcome == .invalid, "\(result.diagnostics)")
        #expect(result.diagnostics.contains {
            $0.code == "profile.period-precision" && $0.location.hasSuffix(".resource.occurredPeriod")
        })
    }

    @Test
    func provenanceOrdersAllFractionDigits() throws {
        let record = try recordForChronology()
        let prefix = String(repeating: "0", count: 110)
        let ordered = try Fixtures.json(of: record, changing: "Provenance") { root in
            root.removeValue(forKey: "occurredDateTime")
            root["occurredPeriod"] = [
                "start": "2026-01-01T08:00:00.\(prefix)1Z",
                "end": "2026-01-01T09:00:00.\(prefix)2+01:00"
            ]
        }
        // The original graph cannot be decoded by the pinned FMCore scanner at this precision.
        let result = WearableProfileValidator.validate(graphJSON: ordered, kind: .active)
        #expect(result.outcome == .indeterminate, "\(result.diagnostics)")
        #expect(result.diagnostics.contains { $0.code == "profile.graph-model-decode" })
        #expect(!result.diagnostics.contains { $0.code == "per-1" || $0.code == "profile.period-precision" })

        let representable = try Fixtures.json(of: record, changing: "Provenance") { root in
            root.removeValue(forKey: "occurredDateTime")
            root["occurredPeriod"] = [
                "start": "2026-01-01T08:00:00.0001Z",
                "end": "2026-01-01T09:00:00.0002+01:00"
            ]
        }
        let graph = try ExchangeGraph(validating: representable, kind: .active)
        let typedResult = WearableProfileValidator.validate(graph: graph)
        #expect(typedResult.outcome == .indeterminate, "\(typedResult.diagnostics)")
        #expect(typedResult == WearableProfileValidator.validate(graphJSON: representable, kind: .active))
        #expect(!typedResult.diagnostics.contains {
            $0.code == "per-1" || $0.code == "profile.period-precision" || $0.code == "profile.graph-model-decode"
        })
        #expect(graph.json == representable)

        let reversed = try Fixtures.json(of: record, changing: "Provenance") { root in
            root.removeValue(forKey: "occurredDateTime")
            root["occurredPeriod"] = [
                "start": "2026-01-01T08:00:00.\(prefix)2Z",
                "end": "2026-01-01T09:00:00.\(prefix)1+01:00"
            ]
        }
        let rejected = WearableProfileValidator.validate(graphJSON: reversed, kind: .active)
        #expect(rejected.outcome == .invalid)
        #expect(rejected.diagnostics.contains { $0.code == "per-1" })
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["GROVE_PROVENANCE_PRODUCER_BUNDLE"] != nil
            || ProcessInfo.processInfo.environment["GROVE_PROVENANCE_PRODUCER_REQUIRED"] == "1",
        "Requires the exact retained Withings producer Bundle"
    ))
    func retainedWithingsProducerWhenProvided() throws {
        let path = try #require(ProcessInfo.processInfo.environment["GROVE_PROVENANCE_PRODUCER_BUNDLE"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "a85c4ecae1a32297c276be02563c9e5cefdfa2a338b13e00c03a9ad59a39a529")
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let entries = try #require(graph.bundle.entry)
        let observations = entries.compactMap { entry -> Observation? in
            if case .observation(let observation)? = entry.resource {
                return observation
            }
            return nil
        }
        try #require(observations.count == 1)
        #expect(observations[0].meta?.profile == [Profile.groveMobileHeartRate, Profile.withingsObservation])
        let provenances = entries.compactMap { entry -> Provenance? in
            if case .provenance(let provenance)? = entry.resource {
                return provenance
            }
            return nil
        }
        try #require(provenances.count == 1)
        let provenance = provenances[0]
        #expect(provenance.meta?.profile == [Profile.providersConversionProvenance])
        let source = try #require(provenance.entity?.first?.what.identifier)
        #expect(source.system?.value?.url.absoluteString == "https://study.example.org/identity/NamingSystem/grove-provider-record-v0/provider-test/1")
        #expect(source.value?.value?.string == "v0:provider-test:1:FZrQ8dnrLZ9PyYG2JDMw4h87O6yCJRTQ3Gm5MzJYHso")
        let observationSources = try #require(observations[0].identifier)
        let matches = observationSources.compactMap { try? RoledIdentifier($0) }.filter { $0.role == .sourceRecord }
        let sourceIdentity = try RoledIdentifier(source)
        #expect(matches == [sourceIdentity])
        let result = WearableProfileValidator.validate(graph: graph)
        #expect(graph.json == bytes)
        #expect(result.outcome == .indeterminate)
        WearableGraphReferenceTests.expectSupportingDeferrals(result)
    }

    /// The synthetic repository scope stands for the Withings account when exercising the provider adapter.
    private func adapterSourceRecord(withings: Bool, scope: ExchangeEnvelope.Scope) throws -> SourceRecordIdentity {
        if withings {
            return try scope.identityScope.providerRecord(
                providerCode: .withings,
                sourceType: "getmeas:11",
                providerScope: scope.repositoryScope,
                nativeRecordID: "record-1"
            )
        }
        return try scope.sourceRecord(sourceType: "heart-rate", nativeRecordID: "record-1")
    }
}

extension ConversionProvenanceValidationTests {
    private func recordForChronology() throws -> ExchangeRecord {
        // The shared assembler fixture omits the required vital-signs category. Keep that negative separate from chronology.
        let assembler = try Fixtures.assembler()
        var draft = try Fixtures.draft(assembler: assembler)
        let incompleteRecord = try assembler.assemble(draft).record
        let incomplete = WearableProfileValidator.validate(graphJSON: incompleteRecord.json, kind: .active)
        #expect(incomplete.outcome == .invalid, "\(incomplete.diagnostics)")
        #expect(incomplete.diagnostics.contains { $0.code == "profile.vital-sign-category" && $0.location.hasSuffix(".resource.category") })
        guard case .observation(var observation) = draft.outputs[0].resource else {
            throw ExchangeAssemblyError.noOutputs
        }
        observation.category = [
            CodeableConcept(coding: [Coding(code: "vital-signs", system: "http://terminology.hl7.org/CodeSystem/observation-category")])
        ]
        draft.outputs[0].resource = .observation(observation)
        let record = try assembler.assemble(draft).record
        let unmodified = WearableProfileValidator.validate(graphJSON: record.json, kind: .active)
        #expect(unmodified.outcome == .indeterminate, "\(unmodified.diagnostics)")
        return record
    }
}
