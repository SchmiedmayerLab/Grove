//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if os(iOS)

public import Foundation
public import GroveFoundation
public import SensorKit


@available(iOS 26, *)
extension SRSleepSession: SensorKitSampleProtocol {
    /// The public facts of one sleep session.
    public struct SafeRepresentation: SensorKitSampleSafeRepresentation {
        /// When SensorKit stored the session: the fetch result's timestamp.
        public let timestamp: Date
        /// When the session started.
        public let startDate: Date
        /// The session's length in seconds; zero when the source reports no end event.
        public let duration: TimeInterval
        /// The source's native identifier of the session, exactly as SensorKit reports it.
        public let identifier: String

        /// The ``timestamp``, as an empty range.
        public var timeRange: Range<Date> { timestamp..<timestamp }

        /// Creates the representation of a session SensorKit stored at `timestamp`.
        public init(timestamp: Date, startDate: Date, duration: TimeInterval, identifier: String) {
            self.timestamp = timestamp
            self.startDate = startDate
            self.duration = duration
            self.identifier = identifier
        }
    }

    public static func processIntoSafeRepresentation(
        _ samples: some Sequence<(timestamp: Date, sample: SRSleepSession)>
    ) -> [SafeRepresentation] {
        samples.map { timestamp, sample in
            SafeRepresentation(timestamp: timestamp, startDate: sample.startDate, duration: sample.duration, identifier: sample.identifier)
        }
    }
}


@available(iOS 26, *)
extension Sensor where Sample == SRSleepSession {
    /// The sleep sessions SensorKit records, each with its native identifier.
    @inlinable public static var sleepSessions: Sensor<SRSleepSession> {
        Sensor(
            srSensor: .sleepSessions,
            displayName: "Sleep Sessions",
            dataQuarantineDuration: .hours(24),
            sensorKitFetchReturnType: .object
        )
    }
}

#endif
