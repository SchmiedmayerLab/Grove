//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit) && !os(watchOS)

import Foundation
import HealthKit


/// Serializes the creation of validated CDA documents across the tests that run in parallel.
private let cdaDocumentValidation = NSLock()


extension HKCDADocumentSample {
    /// Creates a CDA document sample that HealthKit validates, one at a time.
    ///
    /// HealthKit validates a new document against the CDA schema with libxml2, whose schema setup is not safe to run
    /// concurrently, so parallel tests create their validated documents through this one lock. The lock serializes
    /// the tests of this target, which runs as its own process; a single process that runs several test targets
    /// would need one lock across them. The metadata parameter mirrors HealthKit's initializer.
    static func validated(
        data: Data,
        start: Date,
        end: Date,
        metadata: [String: Any]? // swiftlint:disable:this discouraged_optional_collection
    ) throws -> HKCDADocumentSample {
        try cdaDocumentValidation.withLock {
            try HKCDADocumentSample(data: data, start: start, end: end, metadata: metadata)
        }
    }
}

#endif
