//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if os(iOS)

import Foundation
import GroveSensorKit
import GroveSensorKitFHIR
import SensorKit
import Testing


@Suite
struct SensorKitSleepPreparationTests {
    private static let instant = Date(timeIntervalSince1970: 1_800_000_000)

    @Test("A prepared sleep session keeps its bounds and native identifier, which enters the retry evidence")
    @available(iOS 26, *)
    func preparationKeepsTheSessionAndItsIdentifier() throws {
        let sample = SRSleepSession.SafeRepresentation(
            timestamp: Self.instant, startDate: Self.instant.addingTimeInterval(-3_600), duration: 3_000, identifier: "native"
        )
        let prepared = try SensorKitPreparedStructuredRecord(sleepSession: sample)
        #expect(prepared.nativePayload == nil)
        let identity = SensorKitSourceRecordID(UUID())
        guard case .sleepSession(let record) = try prepared.sensorKitRecord(sourceRecordID: identity) else {
            Issue.record("Expected a sleep session record")
            return
        }
        #expect(record.sourceRecordID == identity)
        #expect(record.session == DateInterval(start: sample.startDate, duration: 3_000))
        #expect(record.nativeSessionIdentifier == "native")
        let renamed = SRSleepSession.SafeRepresentation(
            timestamp: Self.instant, startDate: sample.startDate, duration: 3_000, identifier: "other"
        )
        #expect(try SensorKitPreparedStructuredRecord(sleepSession: renamed).retryEvidence != prepared.retryEvidence)
        #expect(try SensorKitPreparedStructuredRecord(sleepSession: sample).retryEvidence == prepared.retryEvidence)
    }

    @Test("A sleep session without an identifier or with a negative duration")
    @available(iOS 26, *)
    func emptyIdentifierAndNegativeDuration() throws {
        let unnamed = SRSleepSession.SafeRepresentation(timestamp: Self.instant, startDate: Self.instant, duration: 0, identifier: "")
        guard case .sleepSession(let record) = try SensorKitPreparedStructuredRecord(sleepSession: unnamed)
            .sensorKitRecord(sourceRecordID: SensorKitSourceRecordID(UUID())) else {
            Issue.record("Expected a sleep session record")
            return
        }
        #expect(record.nativeSessionIdentifier == nil)
        let negative = SRSleepSession.SafeRepresentation(timestamp: Self.instant, startDate: Self.instant, duration: -1, identifier: "native")
        #expect(throws: SensorKitRecordError.invalidReportDuration(field: "duration")) {
            try SensorKitPreparedStructuredRecord(sleepSession: negative)
        }
    }
}
#endif
