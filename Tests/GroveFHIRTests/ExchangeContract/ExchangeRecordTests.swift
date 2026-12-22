//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRContract
import ModelsR4
import Testing


@Suite("Exchange records")
struct ExchangeRecordTests {
    typealias Fixtures = ExchangeRecordFixtures

    @Test("Received graph retention agrees with Foundation model encoding")
    func receivedGraphEncodingRetention() throws {
        let active = try Fixtures.record()
        let precise = try Fixtures.record(value: #require(Decimal(string: "72.1234567890123456789")))
        let retraction = try Fixtures.retraction()
        let annotated = try Fixtures.json(of: active, changing: "Observation") { observation in
            observation["note"] = [["text": "e\u{301} é 😀"]]
            observation["_effectiveDateTime"] = [
                "extension": [["url": "https://example.org/precision", "valueString": "fractional"]]
            ]
        }
        let unretained = try Fixtures.json(of: active, changing: "Observation") { $0["unmodeled"] = true }
        for bytes in [active.json, precise.json, retraction.json, annotated, unretained] {
            let model = try JSONDecoder().decode(ModelsR4.Bundle.self, from: bytes)
            let encoded = try ExchangeGraph.wireEncoding(of: model)
            #expect(encoded.tree != nil)
            let reference = try LosslessJSONValue(parsing: ExchangeGraph.wireEncoder.encode(model))
            let candidate = try LosslessJSONValue(parsing: encoded.json)
            let received = try LosslessJSONValue(parsing: bytes)
            #expect(reference.isKept(as: candidate))
            #expect(candidate.isKept(as: reference))
            #expect(received.isKept(as: candidate) == received.isKept(as: reference))
        }
        for record in [active, precise, retraction] {
            let graph = try ExchangeGraph(validating: record.json, kind: record.kind.graphKind)
            #expect(graph.json == record.json)
        }
        #expect(try ExchangeGraph(validating: annotated, kind: .active).json == annotated)
        #expect(throws: ExchangeGraphError.invalidEntries("Serialized Bundle carries content the model does not keep")) {
            try ExchangeGraph(validating: unretained, kind: .active)
        }
    }

    @Test("A checked received graph shares its original tokens and reference indexes")
    func checkedReceivedGraphKeepsOriginalTokensAndReferences() throws {
        let active = try Fixtures.record()
        let retraction = try Fixtures.retraction()
        let decimal = String(decoding: active.json, as: UTF8.self)
            .replacingOccurrences(of: #""value":72"#, with: #""value":72.0"#)
        let decimalBytes = Data(decimal.utf8)
        try #require(decimalBytes != active.json)

        for (bytes, kind) in [(decimalBytes, ExchangeGraph.Kind.active), (retraction.json, .retraction)] {
            let original = try LosslessJSONValue(parsing: bytes)
            let wire = try ExchangeGraph.withCheckedReceivedGraph(validating: bytes, kind: kind) { graph, written, references in
                #expect(written == original)
                #expect(graph.kind == kind)
                for (index, entry) in (graph.bundle.entry ?? []).enumerated() {
                    if let fullURL = entry.fullUrl?.value?.url.absoluteString {
                        #expect(references.entryIndex(for: fullURL) == index)
                        #expect(references.resourceType(for: fullURL) == entry.resource?.resourceType)
                    } else {
                        Issue.record("Checked graph entry has no full URL")
                    }
                }
                return graph.json
            }
            #expect(wire == bytes)
            #expect(try ExchangeGraph(validating: bytes, kind: kind).json == bytes)
        }
    }

    @Test("An ambiguous or missing reference has no checked entry index")
    func ambiguousReferencesHaveNoEntryIndex() throws {
        let record = try Fixtures.record()
        let graph = try ExchangeGraph(validating: record.json, kind: .active)
        let entries = try #require(graph.bundle.entry)
        let entry = try #require(entries.first)
        let duplicate = try #require(entry.fullUrl?.value?.url.absoluteString)
        let references = ExchangeGraph.ReferenceResolutionContext(entries: entries + [entry])
        #expect(references.entryIndex(for: duplicate) == nil)
        #expect(references.resource(for: duplicate) != nil)
        #expect(references.entryIndex(for: "urn:uuid:00000000-0000-0000-0000-000000000000") == nil)
    }

    @Test("Received inspection starts only after retention succeeds")
    func checkedReceivedGraphRefusesUnretainedContentBeforeInspection() throws {
        let record = try Fixtures.record()
        let bytes = try Fixtures.json(of: record, changing: "Observation") { $0["unmodeled"] = true }
        let error = ExchangeGraphError.invalidEntries("Serialized Bundle carries content the model does not keep")
        #expect(throws: error) {
            try ExchangeGraph.withCheckedReceivedGraph(validating: bytes, kind: .active) { _, _, _ in
                Issue.record("Inspection ran before the graph was checked")
            }
        }
        #expect(throws: error) {
            try ExchangeGraph(validating: bytes, kind: .active)
        }
    }

    @Test("A conversion Provenance repeats its record version, keyed as its entry")
    func recordVersionIsRepeated() throws {
        let record = try Fixtures.record()
        #expect(record.kind == .active)
        #expect(record.version.identifier.role == .recordVersion)
        let provenance = try #require(try Fixtures.resources(of: record).first { $0["resourceType"] as? String == "Provenance" })
        let extensions = try #require(provenance["extension"] as? [[String: Any]])
        #expect(extensions.count == 1)
        #expect(extensions[0]["url"] as? String == Canonicals.recordVersionValue)
        let identifier = try #require(extensions[0]["valueIdentifier"] as? [String: Any])
        #expect(identifier["value"] as? String == record.version.identifier.identifier.value)
        try record.verifyVersion(in: Fixtures.identityScope)
    }

    @Test("A record's json is canonical, with no Bundle.identifier, and states Provenance.recorded")
    func recordJSONIsCanonical() throws {
        let record = try Fixtures.record()
        #expect(try LosslessJSONValue(parsing: record.json).canonicalBytes() == record.json)
        let root = try #require(try JSONSerialization.jsonObject(with: record.json) as? [String: Any])
        #expect(root["identifier"] == nil)
        let provenance = try #require(try Fixtures.resources(of: record).first { $0["resourceType"] as? String == "Provenance" })
        #expect(root["timestamp"] as? String == provenance["recorded"] as? String)
    }

    @Test("A record reads back from its own bytes unchanged")
    func recordRoundTrips() throws {
        let record = try Fixtures.record()
        #expect(try ExchangeRecord(validating: record.json) == record)
    }

    @Test("A retried conversion repeats its version, and another instant or value is a new one")
    func versionsFollowContent() throws {
        let record = try Fixtures.record()
        #expect(try Fixtures.record() == record)
        let later = try Fixtures.record(at: Fixtures.instant.addingTimeInterval(1))
        #expect(later.version != record.version)
        #expect(later.outputFullURLs == record.outputFullURLs)
        #expect(try Fixtures.record(value: 73).version != record.version)
    }

    @Test("Reformatted bytes state the same version, and an added id changes no digest")
    func formattingEntersNoVersion() throws {
        let record = try Fixtures.record()
        let tree = try JSONSerialization.jsonObject(with: record.json)
        let reformatted = try ExchangeRecord(validating: JSONSerialization.data(withJSONObject: tree, options: [.prettyPrinted]))
        #expect(reformatted == record)
        try reformatted.verifyVersion(in: Fixtures.identityScope)

        let withID = try Fixtures.json(of: record, changing: "Provenance") { $0["id"] = "not-in-the-digest" }
        try ExchangeRecord(validating: withID).verifyVersion(in: Fixtures.identityScope)
    }

    @Test("A changed decimal lexeme keeps the key's shape but does not recompute")
    func decimalLexemeEntersTheDigest() throws {
        let record = try Fixtures.record()
        let lexeme = String(decoding: record.json, as: UTF8.self).replacingOccurrences(of: #""value":72"#, with: #""value":72.0"#)
        let changed = try ExchangeRecord(validating: Data(lexeme.utf8))
        #expect(changed.version == record.version)
        #expect(throws: ExchangeGraphError.invalidRecordVersion) {
            try changed.verifyVersion(in: Fixtures.identityScope)
        }
    }

    @Test("A grove-record-version that differs from the entry key is refused")
    func recordVersionExtensionMustMatch() throws {
        let record = try Fixtures.record()
        let other = try Fixtures.record(value: 73)
        let tampered = try Fixtures.json(of: record, changing: "Provenance") { provenance in
            var extensions = provenance["extension"] as? [[String: Any]] ?? []
            var identifier = extensions[0]["valueIdentifier"] as? [String: Any] ?? [:]
            identifier["value"] = other.version.identifier.identifier.value
            extensions[0]["valueIdentifier"] = identifier
            provenance["extension"] = extensions
        }
        #expect {
            try ExchangeRecord(validating: tampered)
        } throws: { error in
            (error as? ExchangeGraphError)?.diagnostic.code == "mobile-exchange.record-version-extension"
        }
    }

    @Test("A retraction Provenance carrying grove-record-version is refused")
    func retractionCarriesNoRecordVersionExtension() throws {
        let stated = try #require(try Fixtures.resources(of: Fixtures.record()).first { $0["resourceType"] as? String == "Provenance" }?["extension"])
        let tampered = try Fixtures.json(of: Fixtures.retraction(), changing: "Provenance") { $0["extension"] = stated }
        #expect {
            try ExchangeRecord(validating: tampered)
        } throws: { error in
            (error as? ExchangeGraphError)?.diagnostic.code == "mobile-exchange.record-version-extension"
        }
    }

    @Test("A Bundle states Bundle.timestamp, and every lifecycle Provenance when its record occurred")
    func recordTimes() throws {
        for record in [try Fixtures.record(), try Fixtures.retraction()] {
            var root = try #require(try JSONSerialization.jsonObject(with: record.json) as? [String: Any])
            root["timestamp"] = nil
            let noOccurrence = try Fixtures.json(of: record, changing: "Provenance") { provenance in
                provenance["occurredDateTime"] = nil
                provenance["occurredPeriod"] = nil
            }
            for tampered in [try JSONSerialization.data(withJSONObject: root), noOccurrence] {
                #expect {
                    try ExchangeRecord(validating: tampered)
                } throws: { error in
                    (error as? ExchangeGraphError)?.diagnostic.code == "mobile-exchange.record-times"
                }
            }
        }
    }

    @Test("A retraction carries its key on the entry alone, and that key ignores its times")
    func retractionKey() throws {
        let record = try Fixtures.retraction()
        #expect(record.kind == .retraction)
        #expect(record.version.identifier.role == .recordRetraction)
        #expect(record.outputFullURLs.isEmpty)
        let provenance = try #require(try Fixtures.resources(of: record).first { $0["resourceType"] as? String == "Provenance" })
        #expect(provenance["extension"] == nil)
        try record.verifyVersion(in: Fixtures.identityScope)

        let reported = try Fixtures.retraction(occurred: .period(start: nil, end: Fixtures.instant), at: Fixtures.instant.addingTimeInterval(60))
        #expect(reported.version == record.version)
    }

    @Test("A retraction names the shared application Device literally, with its host")
    func retractionStatesItsAssembler() throws {
        let record = try Fixtures.retraction()
        let resources = try Fixtures.resources(of: record)
        #expect(resources.compactMap { $0["resourceType"] as? String }.sorted() == ["Device", "Device", "Provenance"])
        let active = try Fixtures.record()
        #expect(record.sharedNodeFullURLs == active.sharedNodeFullURLs)
    }

    @Test("A retraction read back from bytes states no subject, as nothing in it does")
    func retractionSubject() throws {
        let record = try Fixtures.retraction()
        #expect(record.subject == (try Fixtures.subject()).identifier)
        #expect(try ExchangeRecord(validating: record.json).subject == nil)
        #expect(try ExchangeRecord(validating: Fixtures.record().json).subject == (try Fixtures.subject()).identifier)
    }

    #if canImport(ObjectiveC)
    /// A read-back's Foundation temporaries would otherwise stay in the caller's pool until a whole drain finishes: ~15 KB
    /// per record here without the read-back's own pool, nothing with it. Live heap bytes are process-wide and other suites
    /// run concurrently, so the smallest growth over two rounds is held to a bound well between the two.
    @Test(
        "Reading a record back leaves no Foundation temporaries in the caller's autorelease pool",
        .disabled(if: ProcessInfo.processInfo.environment["CI"] != nil, "Process-wide heap measurement is too noisy on shared CI runners")
    )
    func readBackDrainsItsOwnTemporaries() throws {
        func liveHeapBytes() -> Int {
            var statistics = malloc_statistics_t()
            malloc_zone_statistics(nil, &statistics)
            return Int(statistics.size_in_use)
        }
        var device = RecordingDevice()
        device.name = "Apple Watch"
        device.manufacturer = "Apple Inc."
        device.model = "Watch"
        device.hardwareVersion = "Watch7,1"
        device.softwareVersion = "11.0"
        let assembler = try Fixtures.assembler(studies: [Fixtures.enrollment()])
        let stored = try Fixtures.record(recordingDevice: device, assembler: assembler).json
        let iterations = 300
        let round = {
            try autoreleasepool {
                let before = liveHeapBytes()
                for _ in 0..<iterations {
                    _ = try ExchangeRecord(validating: stored)
                }
                return liveHeapBytes() - before
            }
        }
        _ = try round()
        let retained = min(try round(), try round())
        #expect(retained < 2 << 20, "\(retained) bytes stayed in the caller's pool over \(iterations) read-backs")
    }
    #endif
}
