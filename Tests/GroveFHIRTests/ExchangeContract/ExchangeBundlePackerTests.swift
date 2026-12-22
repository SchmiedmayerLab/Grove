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


/// A literal reference a test adds to a packed Bundle, in `element` of the entry at `referrer`, or in a
/// `workflow-supportingInfo` extension when `element` is `extension`.
private struct AddedReference {
    let referrer: String
    let element: String
    let target: String

    /// `graph`'s JSON with this reference added.
    func applied(to graph: ExchangeGraph) throws -> Data {
        var root = try #require(try JSONSerialization.jsonObject(with: graph.json) as? [String: Any])
        var entries = try #require(root["entry"] as? [[String: Any]])
        let index = try #require(entries.firstIndex { $0["fullUrl"] as? String == referrer })
        var resource = try #require(entries[index]["resource"] as? [String: Any])
        let reference: [String: Any] = ["reference": target]
        let item: [String: Any] = element == "extension"
            ? ["url": "http://hl7.org/fhir/StructureDefinition/workflow-supportingInfo", "valueReference": reference]
            : reference
        resource[element] = (resource[element] as? [[String: Any]] ?? []) + [item]
        entries[index]["resource"] = resource
        root["entry"] = entries
        return try JSONSerialization.data(withJSONObject: root)
    }
}


@Suite("Exchange Bundle packer")
struct ExchangeBundlePackerTests {
    private typealias Fixtures = ExchangeRecordFixtures

    private static func expectedPackedBytes(
        for staged: ExchangeRecord,
        entries: [LosslessJSONValue],
        including shared: Set<String> = []
    ) throws -> Data {
        let original = try LosslessJSONValue(parsing: staged.json)
        var expected = try #require(original.object)
        let membership = shared.union(staged.entries.map(\.fullURL))
        expected["entry"] = .array(entries.filter { entry in
            guard let url = entry.object?["fullUrl"]?.string else {
                return false
            }
            return membership.contains(url)
        })
        return LosslessJSONValue.object(expected).canonicalBytes()
    }

    @Test("Records share one entry per shared node, and each keeps its version")
    func dedupesSharedNodes() throws {
        let assembler = try Fixtures.assembler(studies: [Fixtures.enrollment()])
        var device = RecordingDevice()
        device.name = "Strap"
        let records = try (1...3).map { try Fixtures.record(nativeRecordID: "record-\($0)", recordingDevice: device, assembler: assembler) }
        var packer = ExchangeBundlePacker(kind: .active)
        for record in records {
            #expect(try packer.insert(record) == .inserted)
        }
        #expect(packer.recordCount == 3)
        let graph = try packer.bundle(packedAt: Fixtures.instant)
        let sharedNodes = records[0].sharedNodeFullURLs
        #expect(graph.bundle.entry?.count == sharedNodes.count + 3 * 2)
        let unpacked = try graph.records()
        #expect(unpacked.map(\.version) == records.map(\.version))
        #expect(unpacked.map(\.sharedNodeFullURLs) == records.map(\.sharedNodeFullURLs))
        for record in unpacked {
            try record.verifyVersion(in: Fixtures.identityScope)
        }
    }

    @Test("Record preflight sizes shared and disjoint closures in packed order")
    func recordPlan() throws {
        let enrolled = try Fixtures.assembler(studies: [Fixtures.enrollment()])
        let unrelated = try Fixtures.assembler(operatingSystemVersion: "26.1.0")
        let staged = try [
            Fixtures.record(nativeRecordID: "enrolled-1", assembler: enrolled),
            Fixtures.record(nativeRecordID: "unrelated", assembler: unrelated),
            Fixtures.record(nativeRecordID: "enrolled-2", at: Fixtures.instant.addingTimeInterval(1), assembler: enrolled)
        ]
        try #require(staged[0].sharedNodeFullURLs.isDisjoint(with: staged[1].sharedNodeFullURLs))
        try #require(staged[0].sharedNodeFullURLs == staged[2].sharedNodeFullURLs)
        var packer = ExchangeBundlePacker(kind: .active)
        for record in staged {
            try #require(packer.insert(record) == .inserted)
        }
        let packed = try packer.bundle(packedAt: Fixtures.instant.addingTimeInterval(3_600))
        let original = String(decoding: packed.json, as: UTF8.self)
        let withLexemes = original.replacingOccurrences(of: #""value":72"#, with: #""value":72.0"#)
        try #require(withLexemes != original)
        let graph = try ExchangeGraph(validating: Data(withLexemes.utf8), kind: .active)
        #expect(graph.recordCount == staged.count)
        let plan = try graph.recordPlan()
        #expect(plan.indices.map { plan.version(at: $0) } == staged.map(\.version))
        let packedURLs = (graph.bundle.entry ?? []).compactMap { $0.fullUrl?.value?.url.absoluteString }
        var total = 0
        for index in plan.indices.reversed() {
            let record = plan.record(at: index)
            let stagedRecord = staged[index]
            #expect(record.outputFullURLs == stagedRecord.outputFullURLs)
            #expect(record.sharedNodeFullURLs == stagedRecord.sharedNodeFullURLs)
            let expectedURLs = Set(stagedRecord.entries.map(\.fullURL))
            #expect(record.entries.map(\.fullURL) == packedURLs.filter { expectedURLs.contains($0) })
            let text = String(decoding: record.json, as: UTF8.self)
            #expect(text.contains(#""value":72.0"#))
            let root = try #require(try JSONSerialization.jsonObject(with: record.json) as? [String: Any])
            let stagedRoot = try #require(try JSONSerialization.jsonObject(with: stagedRecord.json) as? [String: Any])
            #expect(root["timestamp"] as? String == stagedRoot["timestamp"] as? String)
            #expect(plan.byteCount(at: index) == record.json.count)
            total += record.json.count
        }
        #expect(plan.totalByteCount == total)
    }

    @Test("The record plan includes both enrollments in a shared study")
    func recordPlanIncludesBothEnrollments() throws {
        let first = try Fixtures.record(
            nativeRecordID: "first-enrollment",
            assembler: Fixtures.assembler(studies: [Fixtures.enrollment()])
        )
        let second = try Fixtures.record(
            nativeRecordID: "second-enrollment",
            assembler: Fixtures.assembler(studies: [Fixtures.enrollment(enrollment: "enrollment-2")])
        )
        try #require(first.sharedNodeFullURLs != second.sharedNodeFullURLs)
        var packer = ExchangeBundlePacker(kind: .active)
        try #require(packer.insert(first) == .inserted)
        try #require(packer.insert(second) == .inserted)
        let graph = try packer.bundle(packedAt: Fixtures.instant.addingTimeInterval(60))
        let packed = try LosslessJSONValue(parsing: graph.json)
        let entries = try #require(packed.object?["entry"]?.array)
        let shared = first.sharedNodeFullURLs.union(second.sharedNodeFullURLs)
        let plan = try graph.recordPlan()
        #expect(plan.indices.count == 2)
        for (index, staged) in [first, second].enumerated() {
            let bytes = try Self.expectedPackedBytes(for: staged, entries: entries, including: shared)
            #expect(plan.version(at: index) == staged.version)
            #expect(plan.byteCount(at: index) == bytes.count)
            #expect(plan.record(at: index).json == bytes)
        }
    }

    @Test("Packing states the packing instant and the transport id, and changes no record")
    func bundleHeader() throws {
        let record = try Fixtures.record()
        var packer = ExchangeBundlePacker(kind: .active)
        _ = try packer.insert(record)
        let transport = try BusinessIdentifier(system: IdentifierSystem("https://study.example.org/upload"), value: "upload-1")
        let later = Fixtures.instant.addingTimeInterval(3_600)
        let graph = try packer.bundle(packedAt: later, transportIdentifier: transport)
        #expect(graph.transportIdentifier == transport)
        #expect(graph.bundle.timestamp?.value?.description == ExchangeInstant.utcLexeme(later))
        #expect(try graph.records() == [record])
    }

    @Test("A packed Bundle's bytes are canonical")
    func bundleIsCanonical() throws {
        var packer = ExchangeBundlePacker(kind: .active)
        _ = try packer.insert(Fixtures.record())
        _ = try packer.insert(Fixtures.record(nativeRecordID: "record-2"))
        let graph = try packer.bundle(packedAt: Fixtures.instant)
        #expect(try LosslessJSONValue(parsing: graph.json).canonicalBytes() == graph.json)
    }

    @Test("The same version is a duplicate, and adds nothing")
    func duplicateVersion() throws {
        let record = try Fixtures.record()
        var packer = ExchangeBundlePacker(kind: .active)
        #expect(try packer.insert(record) == .inserted)
        let byteCount = packer.byteCount
        #expect(try packer.insert(record) == .duplicate)
        #expect(packer.recordCount == 1)
        #expect(packer.byteCount == byteCount)
    }

    @Test("A duplicate of a packed record is reported even once the packer is full")
    func duplicateOfFullPacker() throws {
        let record = try Fixtures.record()
        var packer = ExchangeBundlePacker(kind: .active, maximumRecords: 1)
        _ = try packer.insert(record)
        #expect(packer.isFull)
        #expect(try packer.insert(record) == .duplicate)
    }

    @Test("The Bundle byte count equals the packed Bundle's size, with shared nodes and an escaped transport id")
    func bundleByteCount() throws {
        let assembler = try Fixtures.assembler(studies: [Fixtures.enrollment()])
        var device = RecordingDevice()
        device.name = "Strap"
        let transport = try BusinessIdentifier(system: IdentifierSystem("https://study.example.org/upload"), value: "upload-\"\\é")
        var packer = ExchangeBundlePacker(kind: .active)
        let empty = try packer.bundleByteCount(packedAt: Fixtures.instant)
        #expect(empty == ExchangeGraph.Kind.active.bundleBytes(entries: [], timestamp: ExchangeInstant.utcLexeme(Fixtures.instant)).json.count)
        for index in 1...3 {
            let record = try Fixtures.record(nativeRecordID: "record-\(index)", recordingDevice: device, assembler: assembler)
            #expect(try packer.insert(record) == .inserted)
            for identifier in [nil, transport] {
                let size = try packer.bundleByteCount(packedAt: Fixtures.instant, transportIdentifier: identifier)
                #expect(try size == packer.bundle(packedAt: Fixtures.instant, transportIdentifier: identifier).json.count)
            }
            let beforeDuplicate = try packer.bundleByteCount(packedAt: Fixtures.instant)
            #expect(try packer.insert(record) == .duplicate)
            #expect(try packer.bundleByteCount(packedAt: Fixtures.instant) == beforeDuplicate)
        }
    }

    @Test("The same version stating an entry the Bundle doesn't hold goes into the next Bundle")
    func sameVersionWithANewEntryIsDeferred() throws {
        // A changed enrollment is a new ResearchSubject, which stays outside the record version.
        let packed = try Fixtures.record(assembler: Fixtures.assembler(studies: [Fixtures.enrollment()]))
        let reenrolled = try Fixtures.record(
            assembler: Fixtures.assembler(studies: [Fixtures.enrollment(enrollment: "enrollment-2")])
        )
        #expect(reenrolled.version == packed.version)
        #expect(reenrolled.sharedNodeFullURLs != packed.sharedNodeFullURLs)
        var packer = ExchangeBundlePacker(kind: .active)
        #expect(try packer.insert(packed) == .inserted)
        let byteCount = packer.byteCount
        #expect(try packer.insert(reenrolled) == .deferred)
        #expect(packer.recordCount == 1)
        #expect(packer.byteCount == byteCount)
        var next = ExchangeBundlePacker(kind: .active)
        #expect(try next.insert(reenrolled) == .inserted)
        let records = try packer.bundle(packedAt: Fixtures.instant).records() + next.bundle(packedAt: Fixtures.instant).records()
        #expect(records.map(\.version) == [packed.version, packed.version])
        #expect(records.map(\.json) == [packed.json, reenrolled.json])
    }

    @Test("A second version of a packed source record is deferred")
    func secondVersionIsDeferred() throws {
        var packer = ExchangeBundlePacker(kind: .active)
        _ = try packer.insert(Fixtures.record())
        #expect(try packer.insert(Fixtures.record(at: Fixtures.instant.addingTimeInterval(1))) == .deferred)
        #expect(packer.recordCount == 1)
    }

    @Test("A record past either cap is deferred from a non-empty packer")
    func capsDefer() throws {
        var byRecords = ExchangeBundlePacker(kind: .active, maximumRecords: 1)
        #expect(!byRecords.isFull)
        #expect(try byRecords.insert(Fixtures.record()) == .inserted)
        #expect(byRecords.isFull)
        #expect(try byRecords.insert(Fixtures.record(nativeRecordID: "record-2")) == .deferred)

        let first = try Fixtures.record()
        var unbounded = ExchangeBundlePacker(kind: .active)
        _ = try unbounded.insert(first)
        var byBytes = ExchangeBundlePacker(kind: .active, maximumBytes: unbounded.byteCount + 1)
        #expect(try byBytes.insert(first) == .inserted)
        #expect(!byBytes.isFull)
        #expect(try byBytes.insert(Fixtures.record(nativeRecordID: "record-2")) == .deferred)
        #expect(byBytes.recordCount == 1)
    }

    @Test("A cap counts only what a record adds: its shared nodes may already be packed")
    func capCountsNewEntries() throws {
        let first = try Fixtures.record()
        let second = try Fixtures.record(nativeRecordID: "record-2")
        var unbounded = ExchangeBundlePacker(kind: .active)
        _ = try unbounded.insert(first)
        _ = try unbounded.insert(second)
        var packer = ExchangeBundlePacker(kind: .active, maximumBytes: unbounded.byteCount)
        _ = try packer.insert(first)
        #expect(try packer.insert(second) == .inserted)
        #expect(packer.byteCount == unbounded.byteCount)
        #expect(packer.isFull)
    }

    @Test("An empty packer of the record's kind admits any one record, over the byte cap too")
    func emptyPackerAdmitsAnyRecord() throws {
        var packer = ExchangeBundlePacker(kind: .active, maximumBytes: 1)
        #expect(try packer.insert(Fixtures.record()) == .inserted)
        #expect(packer.isFull)
        #expect(try packer.bundle(packedAt: Fixtures.instant).records().count == 1)
    }

    @Test("Other tokens under a packed fullUrl fail closed")
    func conflictingNode() throws {
        let record = try Fixtures.record()
        let tampered = try Fixtures.json(of: Fixtures.record(nativeRecordID: "record-2"), changing: "Device") { $0["manufacturer"] = "Another" }
        let conflicting = try ExchangeRecord(validating: tampered)
        let device = try #require(conflicting.entries.first { record.sharedNodeFullURLs.contains($0.fullURL) })
        var packer = ExchangeBundlePacker(kind: .active)
        _ = try packer.insert(record)
        #expect(throws: ExchangeBundlePacker.Failure.conflictingNode(fullURL: device.fullURL)) {
            _ = try packer.insert(conflicting)
        }
    }

    @Test("Other tokens under a packed record version fail closed, as an altered retry")
    func alteredRetry() throws {
        let record = try Fixtures.record()
        let lexeme = String(decoding: record.json, as: UTF8.self).replacingOccurrences(of: #""value":72"#, with: #""value":72.0"#)
        let altered = try ExchangeRecord(validating: Data(lexeme.utf8))
        var packer = ExchangeBundlePacker(kind: .active)
        _ = try packer.insert(record)
        #expect(throws: ExchangeBundlePacker.Failure.conflictingNode(fullURL: record.outputFullURLs[0])) {
            _ = try packer.insert(altered)
        }
    }

    @Test("Active and retraction records never mix")
    func mixedKinds() throws {
        var active = ExchangeBundlePacker(kind: .active)
        #expect(throws: ExchangeBundlePacker.Failure.mixedKinds) {
            _ = try active.insert(Fixtures.retraction())
        }
        var retraction = ExchangeBundlePacker(kind: .retraction)
        #expect(throws: ExchangeBundlePacker.Failure.mixedKinds) {
            _ = try retraction.insert(Fixtures.record())
        }
    }

    @Test("Records of another subject are refused, retractions too")
    func mixedSubjects() throws {
        let other = try Fixtures.assembler(subject: Fixtures.subject("participant-002"))
        var active = ExchangeBundlePacker(kind: .active)
        _ = try active.insert(Fixtures.record())
        #expect(throws: ExchangeBundlePacker.Failure.mixedSubjects) {
            _ = try active.insert(Fixtures.record(nativeRecordID: "record-2", assembler: other))
        }
        var retraction = ExchangeBundlePacker(kind: .retraction)
        _ = try retraction.insert(Fixtures.retraction())
        #expect(throws: ExchangeBundlePacker.Failure.mixedSubjects) {
            _ = try retraction.insert(Fixtures.retraction(nativeRecordID: "record-2", assembler: other))
        }
    }

    @Test("One participant's enrolled records pack, whichever Patient snapshot or logical reference names them")
    func studyContextFollowsTheSubjectNotItsReference() throws {
        func bundled(bornOn date: String) throws -> Subject {
            var patient = Patient()
            patient.birthDate = FHIRPrimitive(try FHIRDate(date))
            return .bundled(try Fixtures.subject().identifier, patient)
        }
        let subjects = [try bundled(bornOn: "1980-01-01"), try bundled(bornOn: "1980-01-02"), try Fixtures.subject()]
        var packer = ExchangeBundlePacker(kind: .active)
        for (index, subject) in subjects.enumerated() {
            let assembler = try Fixtures.assembler(subject: subject, studies: [Fixtures.enrollment()])
            #expect(try packer.insert(Fixtures.record(nativeRecordID: "record-\(index)", assembler: assembler)) == .inserted)
        }
        let records = try packer.bundle(packedAt: Fixtures.instant).records()
        #expect(records.count == subjects.count)
        #expect(Set(records.map(\.subject)) == [try Fixtures.subject().identifier])
    }

    @Test("A literal reference to an output of another record is refused")
    func crossRecordLiteralReference() throws {
        let first = try Fixtures.record()
        let second = try Fixtures.record(nativeRecordID: "record-2")
        var packer = ExchangeBundlePacker(kind: .active)
        _ = try packer.insert(first)
        _ = try packer.insert(second)
        var root = try #require(try JSONSerialization.jsonObject(with: packer.bundle(packedAt: Fixtures.instant).json) as? [String: Any])
        var entries = try #require(root["entry"] as? [[String: Any]])
        let index = try #require(entries.firstIndex { $0["fullUrl"] as? String == second.outputFullURLs.first })
        var output = try #require(entries[index]["resource"] as? [String: Any])
        output["derivedFrom"] = [["reference": try #require(first.outputFullURLs.first)]]
        entries[index]["resource"] = output
        root["entry"] = entries
        let tampered = try JSONSerialization.data(withJSONObject: root)
        #expect {
            try ExchangeGraph(validating: tampered, kind: .active)
        } throws: { error in
            (error as? ExchangeGraphError)?.diagnostic.code == "mobile-exchange.cross-record-reference"
        }
    }

    @Test("No literal reference reaches a lifecycle Provenance, not even its own record's")
    func provenanceLiteralReference() throws {
        let first = try Fixtures.record()
        let second = try Fixtures.record(nativeRecordID: "record-2")
        var packer = ExchangeBundlePacker(kind: .active)
        _ = try packer.insert(first)
        _ = try packer.insert(second)
        let graph = try packer.bundle(packedAt: Fixtures.instant)
        let output = try #require(second.outputFullURLs.first)
        let recordEntries = Set([first.version.fullURL, second.version.fullURL] + first.outputFullURLs + second.outputFullURLs)
        let shared = try #require(
            graph.bundle.entry?.compactMap { $0.fullUrl?.value?.url.absoluteString }.first { !recordEntries.contains($0) }
        )
        let references = [
            AddedReference(referrer: output, element: "extension", target: first.version.fullURL),
            AddedReference(referrer: output, element: "basedOn", target: first.version.fullURL),
            AddedReference(referrer: output, element: "extension", target: second.version.fullURL),
            AddedReference(referrer: second.version.fullURL, element: "extension", target: first.version.fullURL),
            AddedReference(referrer: shared, element: "extension", target: first.version.fullURL)
        ]
        for reference in references {
            let tampered = try reference.applied(to: graph)
            #expect {
                try ExchangeGraph(validating: tampered, kind: .active)
            } throws: { error in
                (error as? ExchangeGraphError)?.diagnostic.code == "mobile-exchange.cross-record-reference"
            }
        }
    }

    @Test("No literal reference reaches a retraction Provenance")
    func retractionProvenanceLiteralReference() throws {
        let first = try Fixtures.retraction()
        let second = try Fixtures.retraction(nativeRecordID: "record-2")
        var packer = ExchangeBundlePacker(kind: .retraction)
        _ = try packer.insert(first)
        _ = try packer.insert(second)
        let graph = try packer.bundle(packedAt: Fixtures.instant)
        let device = try #require(graph.bundle.entry?.first { entry in
            if case .device? = entry.resource { true } else { false }
        }?.fullUrl?.value?.url.absoluteString)
        for referrer in [second.version.fullURL, device] {
            let tampered = try AddedReference(referrer: referrer, element: "extension", target: first.version.fullURL).applied(to: graph)
            #expect {
                try ExchangeGraph(validating: tampered, kind: .retraction)
            } throws: { error in
                (error as? ExchangeGraphError)?.diagnostic.code == "mobile-exchange.cross-record-reference"
            }
        }
    }

    @Test("A retraction Bundle holds N records, and the first accepted of a source record wins")
    func retractions() throws {
        let first = try Fixtures.retraction()
        let reported = try Fixtures.retraction(occurred: .period(start: nil, end: Fixtures.instant), at: Fixtures.instant.addingTimeInterval(60))
        let second = try Fixtures.retraction(nativeRecordID: "record-2")
        var packer = ExchangeBundlePacker(kind: .retraction)
        #expect(try packer.insert(first) == .inserted)
        #expect(try packer.insert(reported) == .duplicate)
        #expect(try packer.insert(second) == .inserted)
        let graph = try packer.bundle(packedAt: Fixtures.instant)
        #expect(graph.kind == .retraction)
        let records = try graph.records()
        #expect(records.map(\.version) == [first.version, second.version])
        // The two records share the application Device and its host.
        #expect(graph.bundle.entry?.count == 4)
        #expect(records[0].json == first.json)
        let plan = try graph.recordPlan()
        #expect(graph.recordCount == 2)
        #expect(plan.indices.map { plan.version(at: $0) } == [first.version, second.version])
        let packed = try LosslessJSONValue(parsing: graph.json)
        let entries = try #require(packed.object?["entry"]?.array)
        let expected = try [first, second].map { try Self.expectedPackedBytes(for: $0, entries: entries) }
        #expect(plan.indices.map { plan.record(at: $0).json } == expected)
        #expect(plan.totalByteCount == expected.reduce(0) { $0 + $1.count })
    }

    @Test("An empty packer has no Bundle to state")
    func emptyBundle() throws {
        #expect(throws: ExchangeGraphError.ruleViolation(.mobileExchangeEntryRequired)) {
            _ = try ExchangeBundlePacker(kind: .active).bundle(packedAt: Fixtures.instant)
        }
    }

    @Test("A Bundle of up to the default cap is valid", .timeLimit(.minutes(1)))
    func manyRecords() throws {
        let assembler = try Fixtures.assembler(studies: [Fixtures.enrollment()])
        var packer = ExchangeBundlePacker(kind: .active)
        for index in 0..<500 {
            _ = try packer.insert(Fixtures.record(nativeRecordID: "record-\(index)", assembler: assembler))
        }
        let graph = try packer.bundle(packedAt: Fixtures.instant)
        #expect(try graph.records().count == 500)
    }
}
