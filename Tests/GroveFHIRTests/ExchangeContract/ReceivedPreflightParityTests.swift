//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4
import Testing

@testable import GroveFHIRContract

struct ReceivedPreflightParityTests {
    private enum Outcome: Equatable {
        case accepted(Data, ProfileValidationResult, [Data])
        case invalid(ExchangeGraphError)
        case model(ExchangeGraphError)
        case parserLimit(ExchangeGraphError)
    }

    private func outcome(_ bytes: Data, literal: Bool, kind: ExchangeGraph.Kind = .active) throws -> Outcome {
        let graph: ExchangeGraph
        do {
            graph = try ExchangeGraph(profileValidating: bytes, kind: kind, preferLiteralPreflight: literal)
        } catch {
            switch error {
            case .invalid(let failure): return .invalid(failure)
            case .model(let failure): return .model(failure)
            case .parserLimit(let failure): return .parserLimit(failure)
            }
        }
        return .accepted(graph.json, WearableProfileValidator.validate(graph: graph), try graph.records().map(\.json))
    }

    private func literalEligible(_ bytes: Data) -> Bool {
        var scanner = StrictJSONScanner(bytes)
        guard (try? scanner.validate()) != nil,
              scanner.maximumContainerDepth <= SerializedGraphObject.maximumContainerDepth,
              let original = try? LosslessJSONValue(parsing: bytes) else {
            return false
        }
        return SerializedGraphObject.literalBundle(original) != nil
    }

    private func check(_ bytes: Data, eligible: Bool, kind: ExchangeGraph.Kind = .active) throws -> Outcome {
        #expect(literalEligible(bytes) == eligible)
        let baseline = try outcome(bytes, literal: false, kind: kind)
        let candidate = try outcome(bytes, literal: true, kind: kind)
        #expect(candidate == baseline)
        if case let .accepted(retained, profile, _) = candidate {
            #expect(retained == bytes)
            #expect(WearableProfileValidator.validate(graphJSON: bytes, kind: kind) == profile)
        }
        return candidate
    }

    private func changeObservation(
        _ bytes: Data, _ mutation: (inout [String: LosslessJSONValue]) -> Void
    ) throws -> Data {
        var root = try #require(LosslessJSONValue(parsing: bytes).object)
        var entries = try #require(root["entry"]?.array)
        let index = try #require(entries.firstIndex { $0.object?["resource"]?.object?["resourceType"]?.string == "Observation" })
        var entry = try #require(entries[index].object)
        var observation = try #require(entry["resource"]?.object)
        mutation(&observation)
        entry["resource"] = .object(observation)
        entries[index] = .object(entry)
        root["entry"] = .array(entries)
        return LosslessJSONValue.object(root).canonicalBytes()
    }

    @Test
    func generatedRecordAndLiteralPolicyFailuresAgree() throws {
        let original = try ExchangeRecordFixtures.record().json
        let bytes = Data([0x20]) + original + Data([0x0A])
        let accepted = try check(bytes, eligible: true)
        guard case .accepted = accepted else {
            Issue.record("Expected producer graph to validate")
            return
        }

        let retraction = try ExchangeRecordFixtures.retraction().json
        _ = try check(retraction, eligible: true, kind: .retraction)
        let numeric = try changeObservation(original) { observation in
            if var quantity = observation["valueQuantity"]?.object {
                quantity["value"] = .number("72.0")
                observation["valueQuantity"] = .object(quantity)
            }
        }
        guard case .accepted = try check(numeric, eligible: true) else {
            Issue.record("Exact retained decimal lexeme should remain accepted")
            return
        }
        let contained = try changeObservation(original) { $0["unknown"] = .object(["reference": .string("#hidden")]) }
        #expect(try check(contained, eligible: true) == .invalid(.ruleViolation(.mobileExchangeContainedResourceProhibited)))
        let identifier = try changeObservation(original) { observation in
            // Place a Grove-typed identifier inside an unknown object. Pre-model identity checks still inspect it.
            observation["unknown"] = .object([
                "type": .object(["coding": .array([.object(["system": .string(Canonicals.identifierRoleCodeSystemValue)])])]),
                "system": .string("not-a-grove-namespace")
            ])
        }
        #expect(try check(identifier, eligible: true) == .invalid(.ruleViolation(.mobileExchangeOpaqueResourceIdentity)))
        let twoFailures = try changeObservation(identifier) { $0["held"] = .object(["reference": .string("#hidden")]) }
        #expect(try check(twoFailures, eligible: true) == .invalid(.ruleViolation(.mobileExchangeContainedResourceProhibited)))
    }

    @Test
    func modeledContainmentPreservesEarlierResourceFailures() throws {
        let original = try ExchangeRecordFixtures.record().json
        let contained = try changeObservation(original) {
            $0["contained"] = .array([.object(["resourceType": .string("Patient"), "id": .string("hidden")])])
        }
        let fragment = try changeObservation(original) {
            $0["subject"] = .object(["reference": .string("#hidden")])
        }
        func outputEntry(_ data: Data) throws -> LosslessJSONValue {
            let entries = try #require(LosslessJSONValue(parsing: data).object?["entry"]?.array)
            return try #require(entries.first { $0.object?["resource"]?.object?["resourceType"] == .string("Observation") })
        }

        var active = try #require(LosslessJSONValue(parsing: original).object)
        active["entry"] = .array([try outputEntry(fragment), try outputEntry(contained)])
        var retraction = try #require(LosslessJSONValue(parsing: ExchangeRecordFixtures.retraction().json).object)
        retraction["entry"] = .array([try outputEntry(contained)])

        struct ContainmentCase {
            let root: [String: LosslessJSONValue]
            let kind: ExchangeGraph.Kind
            let failure: ExchangeGraphError
        }
        let cases = [
            ContainmentCase(root: active, kind: .active, failure: .ruleViolation(.mobileExchangeContainedResourceProhibited)),
            ContainmentCase(root: retraction, kind: .retraction, failure: .ruleViolation(.mobileRetractionNoClinicalCopy))
        ]
        for scenario in cases {
            let bytes = LosslessJSONValue.object(scenario.root).canonicalBytes()
            #expect(try check(bytes, eligible: true, kind: scenario.kind) == .invalid(scenario.failure))
            let model = try JSONDecoder().decode(ModelsR4.Bundle.self, from: bytes)
            #expect(throws: scenario.failure) { try ExchangeGraph(kind: scenario.kind, bundle: model) }
        }
    }

    @Test
    func retentionAndFallbackPreserveErrorOrder() throws {
        let original = try ExchangeRecordFixtures.record().json
        let unknown = try changeObservation(original) { $0["unknown"] = .string("not a model member") }
        #expect(try check(unknown, eligible: true) == .model(.invalidEntries("Serialized Bundle carries content the model does not keep")))
        let unicode = try changeObservation(original) { $0["unknown"] = .string("é") }
        #expect(try check(unicode, eligible: false) == .model(.invalidEntries("Serialized Bundle carries content the model does not keep")))
        let controlKey = try changeObservation(original) { $0["\u{0000}"] = .string("unknown") }
        _ = try check(controlKey, eligible: false)
        let nonCanonicalKey = try changeObservation(original) { $0["é"] = .string("unknown") }
        _ = try check(nonCanonicalKey, eligible: false)
        for number in ["9007199254740993", "1e-999", "1.000000000000000000001"] {
            let numeric = try changeObservation(original) { $0["unknown"] = .number(number) }
            _ = try check(numeric, eligible: false)
        }
        let malformed = try changeObservation(original) { $0["unknown"] = .object(["type": .object(["coding": .array([.string("malformed")])])]) }
        _ = try check(malformed, eligible: false)
        let malformedThenContained = try changeObservation(malformed) { $0["extra"] = .object(["reference": .string("#target")]) }
        #expect(try check(malformedThenContained, eligible: false) == .invalid(.ruleViolation(.mobileExchangeContainedResourceProhibited)))
    }

    private func nestedBundle(depth: Int, leaf: String, prohibited: Bool) -> Data {
        let nested = String(repeating: "[", count: depth - 5)
            + leaf + String(repeating: "]", count: depth - 5)
        let resource = prohibited ? "Account" : "Observation"
        return Data("""
            {"resourceType":"Bundle","entry":[{"resource":{"resourceType":"\(resource)","deep":\(nested)}}]}
            """.utf8)
    }

    @Test
    func scannerBoundaryAndProhibitedTypeUseSignedPreflight() throws {
        for depth in [128, 129, 511, 512, 513, 514] {
            for leaf in ["[]", "{}", "[0]"] {
                for prohibited in [false, true] {
                    let bytes = nestedBundle(depth: depth, leaf: leaf, prohibited: prohibited)
                    var scanner = StrictJSONScanner(bytes)
                    if depth == 514 || (depth == 513 && leaf == "[0]") {
                        #expect(throws: StrictJSONScanner.ScanError.nestingLimit) { try scanner.validate() }
                        #expect(try check(bytes, eligible: false) == .parserLimit(.invalidEntries("Serialized Bundle is not strict JSON")))
                        continue
                    }
                    try scanner.validate()
                    #expect(scanner.maximumContainerDepth == depth)
                    let result = try check(bytes, eligible: depth <= 128)
                    if prohibited {
                        // Foundation can reject the whole input before policy, including the prohibited type.
                        do {
                            _ = try JSONSerialization.jsonObject(with: bytes)
                            #expect(result == .invalid(.ruleViolation(.mobileExchangeEntryResourceType)))
                        } catch {
                            #expect(result == .model(.invalidEntries(String(reflecting: type(of: error)))))
                        }
                    }
                }
            }
        }
    }

    @Test
    func strictAliasesNullsAndMixedFailuresUseSignedPreflight() throws {
        let strict = Outcome.invalid(.invalidEntries("Serialized Bundle is not strict JSON"))
        let duplicateMembers = [
            #"{"resourceType":"Bundle","entry":[],"entry":[]}"#,
            #"{"resourceType":"Bundle","entry":[],"\u0065ntry":[]}"#,
            #"{"resourceType":"Bundle","entry":[{"resource":{"resourceType":"Account","é":1,"e\u0301":2}}]}"#,
            #"{"resourceType":"Bundle","entry":[{"resource":{"resourceType":"Account","resourceType":"Observation"}}]}"#
        ]
        for text in duplicateMembers {
            #expect(try check(Data(text.utf8), eligible: false) == strict)
        }
        let original = try ExchangeRecordFixtures.record().json
        let nullContained = try changeObservation(original) { $0["contained"] = .null }
        let entries = try #require(LosslessJSONValue(parsing: nullContained).object?["entry"]?.array)
        let outputIndex = try #require(entries.firstIndex { $0.object?["resource"]?.object?["contained"] == .null })
        let contained = ExchangeGraphRule.mobileExchangeContainedResourceProhibited.diagnostic(
            at: "Bundle.entry[\(outputIndex)].resource.contained"
        )
        #expect(try check(nullContained, eligible: true) == .invalid(.contractViolation(contained)))
        let nullReference = try changeObservation(original) { $0["unknown"] = .object(["reference": .null]) }
        _ = try check(nullReference, eligible: false)
        let nullResourceType = try changeObservation(original) { $0["resourceType"] = .null }
        #expect(try check(nullResourceType, eligible: false) == .invalid(.invalidEntries("Bundle entry has no resourceType")))
        let invalidNamespace = try changeObservation(original) { observation in
            observation["resourceType"] = .string("Account")
            observation["contained"] = .null
            observation["unknown"] = .object([
                "type": .object(["coding": .array([.object(["system": .string(Canonicals.identifierRoleCodeSystemValue)])])]),
                "system": .null
            ])
        }
        #expect(try check(invalidNamespace, eligible: true) == .invalid(.ruleViolation(.mobileExchangeEntryResourceType)))
        let mixedNull = try changeObservation(original) {
            $0["resourceType"] = .string("Account")
            $0["contained"] = .null
            $0["secondary"] = .object(["reference": .null])
        }
        #expect(try check(mixedNull, eligible: false) == .invalid(.ruleViolation(.mobileExchangeEntryResourceType)))
    }

    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["GROVE_TARGET_PROOF_PRODUCERS_REQUIRED"] == "1"
            || ProcessInfo.processInfo.environment["GROVE_TARGET_PROOF_WITHINGS"] != nil,
        "Requires the exact actual public and retained producer records"
    ))
    func actualProducerGraphsAndMutationsAgree() throws {
        var literalCount = 0
        for name in ["GROVE_TARGET_PROOF_WITHINGS", "GROVE_TARGET_PROOF_HEALTHKIT", "GROVE_PROVENANCE_PRODUCER_BUNDLE"] {
            let path = try #require(ProcessInfo.processInfo.environment[name])
            let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
            let eligible = literalEligible(bytes)
            if eligible { literalCount += 1 }
            guard case .accepted = try check(bytes, eligible: eligible) else {
                Issue.record("Expected actual producer graph to validate")
                continue
            }
            let broken = try changeObservation(bytes) { $0["subject"] = .object(["reference": .string("#missing")]) }
            let brokenEligible = literalEligible(broken)
            let result = try check(broken, eligible: brokenEligible)
            #expect(result == .invalid(.ruleViolation(.mobileExchangeContainedResourceProhibited)))
        }
        #expect(literalCount > 0)
    }
}
