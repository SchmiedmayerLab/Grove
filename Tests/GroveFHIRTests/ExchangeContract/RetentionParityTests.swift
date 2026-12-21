//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4
import Testing

@testable import GroveFHIRContract

struct RetentionParityTests {
    private struct Probe: Encodable {
        let numbers: [Decimal]
        let integers: [Int64]
        let unsigned: UInt64
        let strings: [String?]
        let url: URL
        let data: Data
        let nested: [String: [Bool]]
    }

    private struct ArbitraryKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(intValue: Int) { self.stringValue = String(intValue) }
        init(stringValue: String) { self.stringValue = stringValue }
    }

    private struct KeyProbe: Encodable {
        let keys: [String]

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: ArbitraryKey.self)
            for (index, key) in keys.enumerated() {
                try container.encode(index, forKey: ArbitraryKey(stringValue: key))
            }
        }
    }

    private struct DeferredValue: Encodable {
        func encode(to encoder: any Encoder) throws {
            var container = encoder.unkeyedContainer()
            let nested = container.superEncoder()
            var value = nested.singleValueContainer()
            try value.encode("scalar")
        }
    }

    private func foundation(_ value: some Encodable) throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: ExchangeGraph.wireEncoder.encode(value))
    }

    private func checkDirect(_ observation: Observation, written: LosslessJSONValue) throws {
        let direct = try #require(WireJSONEncoder.losslessTree(observation))
        let legacy = try foundation(observation)
        // == distinguishes number lexemes and every Unicode scalar.
        #expect(direct == legacy)
        #expect(written.isKept(as: direct) == written.isKept(as: legacy))
    }

    @Test
    func primitiveTokensMatchFoundation() throws {
        let numbers = try [
            "72.0", "-0.0", "0.000100", "1E-128", "9.999e126",
            "9007199254740993", "12345678901234567890.123"
        ].map {
            try #require(Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")))
        }
        let sample = Probe(
            numbers: numbers,
            integers: [.min, -1, 0, .max],
            unsigned: .max,
            strings: ["é", "e\u{0301}", "K", "K", "\u{FEFF}😀\u{2028}\u{0000}\n\"\\/", nil],
            url: try #require(URL(string: "https://grovealliance.org/fhir/testing/a%20b?c=d#e")),
            data: Data([0, 1, 255]),
            nested: ["z": [], "A": [true, false]]
        )
        let expected = try foundation(sample)
        let direct = try #require(WireJSONEncoder.losslessTree(sample))
        #expect(direct == expected)
    }

    @Test
    func ambiguousAndUnsupportedEncodingsUseTheFallback() throws {
        #expect(WireJSONEncoder.losslessTree(KeyProbe(keys: ["ordinary", "ordinary"])) == nil)
        #expect(WireJSONEncoder.losslessTree(KeyProbe(keys: ["K", "K"])) == nil)
        #expect(WireJSONEncoder.losslessTree(KeyProbe(keys: ["é"])) == nil)
        #expect(WireJSONEncoder.losslessTree([1.25]) == nil)
        #expect(WireJSONEncoder.losslessTree([Float(1.25)]) == nil)
        #expect(WireJSONEncoder.losslessTree([Date(timeIntervalSince1970: 0)]) == nil)
        #expect(WireJSONEncoder.losslessTree([Decimal.nan]) == nil)
        #expect(WireJSONEncoder.losslessTree(DeferredValue()) == nil)
        #expect(try foundation(KeyProbe(keys: ["ordinary", "ordinary"])) == .object(["ordinary": .number("1")]))
        #expect(try foundation(DeferredValue()) == .array([.string("scalar")]))
    }

    @Test
    func receivedAndAssembledGraphModelsMatchFoundation() throws {
        let record = try ExchangeRecordFixtures.record()
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let assembled = try ExchangeGraph(kind: .active, bundle: graph.bundle)
        for candidate in [assembled, graph] {
            let written = try LosslessJSONValue(parsing: candidate.json)
            let entries = try #require(written.object?["entry"]?.array)
            let models = try #require(candidate.bundle.entry)
            #expect(entries.count == models.count)
            for (entry, model) in zip(entries, models) {
                if case .observation(let observation)? = model.resource {
                    try checkDirect(observation, written: #require(entry.object?["resource"]))
                }
            }
        }
    }

    @Test
    func receivedBundleKeepsOriginalBytesAndProducerEncoding() throws {
        let record = try ExchangeRecordFixtures.record()
        let original = Data([0x20]) + record.json + Data([0x0a])
        let graph = try ExchangeGraph.withCheckedReceivedGraph(validating: original, kind: .active) { checked, written, _ in
            #expect(written.canonicalBytes() == record.json)
            return checked
        }
        #expect(graph.json == original)
        let received = try #require(try WireJSONEncoder.encodeForRetention(graph.bundle))
        let producer = try #require(try WireJSONEncoder.encodeKeepingTree(graph.bundle))
        let expected = try LosslessJSONValue(parsing: producer.json)
        #expect(received.json == nil)
        #expect(received.kept == expected)
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        let tree = try #require(received.tree)
        let actualTree = try JSONSerialization.data(withJSONObject: tree, options: options)
        let priorTree = try JSONSerialization.data(withJSONObject: producer.tree, options: options)
        #expect(actualTree == priorTree)
        let rebuilt = try ExchangeGraph(kind: .active, bundle: graph.bundle)
        #expect(rebuilt.json == producer.json)
        #expect(rebuilt.json != original)
    }

    @Test
    func receivedFallbackKeepsWireBytes() throws {
        for keys in [["ordinary", "ordinary"], ["K", "K"], ["é"]] {
            let value = KeyProbe(keys: keys)
            let received = try #require(try WireJSONEncoder.encodeForRetention(value))
            let prior = try #require(try WireJSONEncoder.encodeKeepingTree(value))
            #expect(received.kept == nil)
            #expect(received.json == prior.json)
        }
        let deferred = try #require(try WireJSONEncoder.encodeForRetention(DeferredValue()))
        let bytes = try WireJSONEncoder.encode(DeferredValue())
        #expect(deferred.kept == nil)
        #expect(deferred.json == bytes)
        let unsupported = try WireJSONEncoder.encodeForRetention([1.25])
        #expect(unsupported == nil)
    }
}
