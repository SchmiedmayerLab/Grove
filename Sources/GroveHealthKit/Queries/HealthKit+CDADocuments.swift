//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit) && !os(watchOS)

public import Foundation
public import HealthKit
import Synchronization


/// The state of one CDA document read, shared between the query's results handler, the waiting task and its
/// cancellation; whichever finishes the read first resumes the task, once, and stops a running query.
@available(iOS 18, macOS 15, *)
final class CDADocumentRead: Sendable {
    private struct State {
        var continuation: CheckedContinuation<HKCDADocumentSample, any Error>?
        var query: HKDocumentQuery?
        var document: HKCDADocumentSample?
        var outcome: Result<HKCDADocumentSample, any Error>?
    }

    private let uuid: UUID
    private let state = Mutex(State())
    /// Stops a query that has not finished on its own.
    private let stop: @Sendable (HKDocumentQuery) -> Void

    init(uuid: UUID, stop: @escaping @Sendable (HKDocumentQuery) -> Void) {
        self.uuid = uuid
        self.stop = stop
    }

    /// Registers the waiting task and its query; returns whether to execute the query, which a read cancelled before
    /// it started does not.
    func start(_ query: HKDocumentQuery, continuation: CheckedContinuation<HKCDADocumentSample, any Error>) -> Bool {
        let outcome = state.withLock { state -> Result<HKCDADocumentSample, any Error>? in
            if let outcome = state.outcome {
                return outcome
            }
            state.continuation = continuation
            state.query = query
            return nil
        }
        guard let outcome else {
            return true
        }
        continuation.resume(with: outcome)
        return false
    }

    /// Stops `query` when the read finished while it was being started, such as by a cancellation between ``start(_:continuation:)``
    /// and executing it: that cancellation's stop came before the query ran.
    func executed(_ query: HKDocumentQuery) {
        if state.withLock({ $0.outcome != nil }) {
            stop(query)
        }
    }

    /// Takes one delivery of the results handler: the read fails on an error or a result that is not the document,
    /// and finishes with the document when the query is done.
    func receive(_ results: [HKDocumentSample], done: Bool, error: (any Error)?) {
        if let error {
            finish(.failure(error), stopsQuery: !done)
            return
        }
        for result in results {
            let accepted = state.withLock { state in
                guard let document = result as? HKCDADocumentSample, document.uuid == uuid, state.document == nil else {
                    return false
                }
                state.document = document
                return true
            }
            guard accepted else {
                finish(.failure(HealthKit.CDADocumentError.unavailable), stopsQuery: !done)
                return
            }
        }
        guard done else {
            return
        }
        let document = state.withLock { $0.document }
        if let document, document.document?.documentData?.isEmpty == false {
            finish(.success(document), stopsQuery: false)
        } else {
            finish(.failure(HealthKit.CDADocumentError.unavailable), stopsQuery: false)
        }
    }

    /// Fails the read with `CancellationError` and stops its query.
    func cancel() {
        finish(.failure(CancellationError()), stopsQuery: true)
    }

    private func finish(_ outcome: Result<HKCDADocumentSample, any Error>, stopsQuery: Bool) {
        let (continuation, query) = state.withLock { state -> (CheckedContinuation<HKCDADocumentSample, any Error>?, HKDocumentQuery?) in
            guard state.outcome == nil else {
                return (nil, nil)
            }
            state.outcome = outcome
            defer {
                state.continuation = nil
                state.query = nil
            }
            return (state.continuation, state.query)
        }
        if stopsQuery, let query {
            stop(query)
        }
        continuation?.resume(with: outcome)
    }
}


@available(iOS 18, macOS 15, *)
extension HealthKit {
    /// Why a CDA document query did not deliver what it was asked for.
    public enum CDADocumentError: Error, Equatable, Sendable {
        /// HealthKit returned a sample that is not a CDA document.
        case unexpectedSample
        /// HealthKit returned no document for the sample, another document, or the document without its bytes: the
        /// sample was deleted, or reading its contents is not authorized.
        case unavailable
    }

    /// Runs an anchored query of CDA document samples, without their contents.
    ///
    /// HealthKit has no typed sample predicate for documents, so this is the document counterpart of
    /// ``query(_:timeRange:anchor:source:limit:predicate:)``. A CDA document's bytes need their own authorization; read
    /// them with ``readCDADocument(_:)``.
    ///
    /// - Parameters:
    ///   - timeRange: The time range the documents' dates fall in.
    ///   - anchor: The anchor to query from, updated to the query's new anchor.
    ///   - source: The sources whose documents to return.
    ///   - limit: The most documents to return, or `nil` for all.
    ///   - predicate: A further predicate the documents match.
    /// - Returns: The added documents and the deleted objects since `anchor`.
    public func queryCDADocuments(
        timeRange: HealthKitQueryTimeRange,
        anchor: inout QueryAnchor,
        source: SourceFilter = .any,
        limit: Int? = nil,
        predicate: NSPredicate? = nil
    ) async throws -> (added: [HKCDADocumentSample], deleted: [HKDeletedObject]) {
        let descriptor = try await cdaDocumentDescriptor(
            timeRange: timeRange,
            anchor: anchor,
            source: source,
            limit: limit,
            predicate: predicate
        )
        let result = try await descriptor.result(for: healthStore)
        let documents = try result.addedSamples.map { sample throws(CDADocumentError) in
            guard let document = sample as? HKCDADocumentSample else {
                throw .unexpectedSample
            }
            return document
        }
        anchor = QueryAnchor(result.newAnchor)
        return (added: documents, deleted: result.deletedObjects)
    }

    /// The anchored query of CDA documents in `timeRange` from `sourceFilter`'s sources that match `filterPredicate`.
    func cdaDocumentDescriptor(
        timeRange: HealthKitQueryTimeRange,
        anchor: QueryAnchor,
        source sourceFilter: SourceFilter,
        limit: Int?,
        predicate filterPredicate: NSPredicate?
    ) async throws -> HKAnchoredObjectQueryDescriptor<HKSample> {
        let type = HKDocumentType(.CDA)
        let basePredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [timeRange.predicate, filterPredicate].compactMap(\.self))
        let sourcePredicate = try await sourcePredicate(for: sourceFilter, predicate: .sample(type: type, predicate: basePredicate))
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [basePredicate, sourcePredicate].compactMap(\.self))
        return HKAnchoredObjectQueryDescriptor(predicates: [.sample(type: type, predicate: predicate)], anchor: anchor.hkAnchor, limit: limit)
    }

    /// Reads one CDA document sample with its contents.
    ///
    /// HealthKit may ask the user to authorize reading the document, so call this from a foreground action. Cancelling
    /// the task stops the query.
    ///
    /// - Parameter document: The document sample, such as one ``queryCDADocuments(timeRange:anchor:source:limit:predicate:)``
    ///   returned.
    /// - Returns: The same document with its bytes.
    /// - Throws: ``CDADocumentError/unavailable`` when HealthKit returns no document with bytes for the sample, or the
    ///   query's error.
    public func readCDADocument(_ document: HKCDADocumentSample) async throws -> HKCDADocumentSample {
        let read = CDADocumentRead(uuid: document.uuid) { [healthStore] in healthStore.stop($0) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let query = HKDocumentQuery(
                    documentType: HKDocumentType(.CDA),
                    predicate: HKQuery.predicateForObject(with: document.uuid),
                    limit: 1,
                    sortDescriptors: nil,
                    includeDocumentData: true
                ) { _, results, done, error in
                    read.receive(results ?? [], done: done, error: error)
                }
                if read.start(query, continuation: continuation) {
                    healthStore.execute(query)
                    read.executed(query)
                }
            }
        } onCancel: {
            read.cancel()
        }
    }
}

#endif
