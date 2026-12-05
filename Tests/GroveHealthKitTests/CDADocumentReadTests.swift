//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit) && !os(watchOS)

import Foundation
@testable import GroveHealthKit
import HealthKit
import Synchronization
import Testing


/// One CDA document read resolves once: with the requested document and its bytes, or with why not, and a read that
/// ends before its query does stops the query.
@Suite
struct CDADocumentReadTests {
    /// Counts the queries a read stops.
    private final class Stops: Sendable {
        private let count = Mutex(0)

        var value: Int {
            count.withLock { $0 }
        }

        func record() {
            count.withLock { $0 += 1 }
        }
    }

    private static let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ClinicalDocument xmlns="urn:hl7-org:v3">
          <typeId root="2.16.840.1.113883.1.3" extension="POCD_HD000040"/>
          <id root="2.16.840.1.113883.19.5" extension="grove-read-1"/>
          <code code="34133-9" codeSystem="2.16.840.1.113883.6.1" displayName="Summarization of Episode Note"/>
          <title>Grove Read Summary</title>
          <effectiveTime value="20260817153000"/>
          <confidentialityCode code="N" codeSystem="2.16.840.1.113883.5.25"/>
          <recordTarget><patientRole><id root="2.16.840.1.113883.19.5" extension="p-1"/>\
        <patient><name><given>Example</given><family>Participant</family></name></patient></patientRole></recordTarget>
          <author><time value="20260817153000"/><assignedAuthor><id root="2.16.840.1.113883.19.5" extension="a-1"/>\
        <assignedPerson><name><given>Ada</given><family>Clinician</family></name></assignedPerson></assignedAuthor></author>
          <custodian><assignedCustodian><representedCustodianOrganization>\
        <id root="2.16.840.1.113883.19.5" extension="c-1"/><name>Example Hospital</name>\
        </representedCustodianOrganization></assignedCustodian></custodian>
          <component><structuredBody><component><section><title>Summary</title><text>Example.</text></section>\
        </component></structuredBody></component>
        </ClinicalDocument>
        """

    private static var query: HKDocumentQuery {
        HKDocumentQuery(documentType: HKDocumentType(.CDA), predicate: nil, limit: 1, sortDescriptors: nil, includeDocumentData: true) { _, _, _, _ in
        }
    }

    /// The one validated document of the suite. HealthKit validates a new document against the CDA schema with
    /// libxml2, whose schema setup is not safe to run concurrently, so the tests share one sample instead of each
    /// creating their own in parallel.
    private static let validatedDocument = Result {
        let start = Date(timeIntervalSince1970: 1_787_005_800)
        return try HKCDADocumentSample(data: Data(xml.utf8), start: start, end: start.addingTimeInterval(60), metadata: nil)
    }

    private static func document() throws -> HKCDADocumentSample {
        try validatedDocument.get()
    }

    /// Runs one read of `uuid` whose query delivers as `deliver` says, and returns its outcome and the stopped queries.
    private static func read(
        _ uuid: UUID,
        cancelFirst: Bool = false,
        _ deliver: @Sendable (CDADocumentRead) -> Void
    ) async -> (Result<HKCDADocumentSample, any Error>, stops: Int) {
        let stops = Stops()
        let read = CDADocumentRead(uuid: uuid) { _ in stops.record() }
        if cancelFirst {
            read.cancel()
        }
        do {
            let document = try await withCheckedThrowingContinuation { continuation in
                if read.start(query, continuation: continuation) {
                    deliver(read)
                }
            }
            return (.success(document), stops.value)
        } catch {
            return (.failure(error), stops.value)
        }
    }

    @Test
    func deliversTheRequestedDocumentWithItsBytes() async throws {
        let document = try Self.document()
        let (outcome, stops) = await Self.read(document.uuid) { read in
            read.receive([document], done: false, error: nil)
            read.receive([], done: true, error: nil)
            read.receive([document], done: true, error: nil)
        }
        #expect(try outcome.get() === document)
        #expect(stops == 0)
    }

    @Test
    func refusesAMissingOrForeignDocument() async throws {
        let document = try Self.document()
        let (missing, missingStops) = await Self.read(document.uuid) { $0.receive([], done: true, error: nil) }
        #expect(throws: HealthKit.CDADocumentError.unavailable) { try missing.get() }
        #expect(missingStops == 0)
        let (foreign, foreignStops) = await Self.read(UUID()) { $0.receive([document], done: false, error: nil) }
        #expect(throws: HealthKit.CDADocumentError.unavailable) { try foreign.get() }
        #expect(foreignStops == 1)
        let (repeated, _) = await Self.read(document.uuid) { $0.receive([document, document], done: true, error: nil) }
        #expect(throws: HealthKit.CDADocumentError.unavailable) { try repeated.get() }
    }

    @Test
    func reportsTheQueryError() async throws {
        let (outcome, stops) = await Self.read(UUID()) { read in
            read.receive([], done: false, error: CocoaError(.fileReadNoPermission))
        }
        #expect(throws: CocoaError(.fileReadNoPermission)) { try outcome.get() }
        #expect(stops == 1)
    }

    @Test
    func cancellationEndsTheReadAndStopsItsQuery() async throws {
        let (running, runningStops) = await Self.read(UUID()) { $0.cancel() }
        #expect(throws: CancellationError.self) { try running.get() }
        #expect(runningStops == 1)
        let (early, earlyStops) = await Self.read(UUID(), cancelFirst: true) { _ in
            Issue.record("A read cancelled before it starts runs no query")
        }
        #expect(throws: CancellationError.self) { try early.get() }
        #expect(earlyStops == 0)
        // Cancelled after the read registered its query but before the query ran: the query is stopped once it runs.
        let (between, betweenStops) = await Self.read(UUID()) { read in
            read.cancel()
            read.executed(Self.query)
        }
        #expect(throws: CancellationError.self) { try between.get() }
        #expect(betweenStops == 2)
    }

    @Test
    func queriesCDADocumentsInTheTimeRangeFromTheAnchor() async throws {
        let healthKit = HealthKit()
        let descriptor = try await healthKit.cdaDocumentDescriptor(
            timeRange: .ever,
            anchor: QueryAnchor(),
            source: .any,
            limit: 3,
            predicate: NSPredicate(format: "%K == %@", HKPredicateKeyPathUUID, UUID() as NSUUID)
        )
        #expect(descriptor.limit == 3)
        #expect(descriptor.anchor == nil)
        #expect(descriptor.predicates.map(\.sampleType) == [HKDocumentType(.CDA)])
        let predicate = try #require(descriptor.predicates.first?.nsPredicate as? NSCompoundPredicate)
        #expect(predicate.compoundPredicateType == .and)
    }
}

#endif
