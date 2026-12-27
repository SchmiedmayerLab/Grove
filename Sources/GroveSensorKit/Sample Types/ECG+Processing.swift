//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import SensorKit


@available(iOS 17.4, *)
extension SensorKitECGSession {
    struct InputReading: Hashable, Sendable {
        let date: Date
        let frequency: Measurement<UnitFrequency>
        let lead: SRElectrocardiogramSample.Lead
        let samples: [Batch.VoltageSample]
    }

    struct InputGroup: Sendable {
        let identifier: String
        let state: SRElectrocardiogramSession.State
        let guidance: SRElectrocardiogramSession.SessionGuidance
        let readings: [InputReading]
    }

    /// A reading with voltage samples and the facts its session object states.
    private struct VoltageReading {
        let state: SRElectrocardiogramSession.State
        let guidance: SRElectrocardiogramSession.SessionGuidance
        let reading: InputReading

        var hertz: Double {
            reading.frequency.converted(to: .hertz).value
        }

        /// By date. Readings with different facts can share a date, so the facts make the order deterministic.
        static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            (lhs.reading.date, lhs.state.rawValue, lhs.guidance.rawValue, lhs.reading.lead.rawValue, lhs.hertz)
                < (rhs.reading.date, rhs.state.rawValue, rhs.guidance.rawValue, rhs.reading.lead.rawValue, rhs.hertz)
        }

        func hasSameFacts(as other: Self) -> Bool {
            state == other.state && guidance == other.guidance
                && reading.lead == other.reading.lead && reading.frequency == other.reading.frequency
        }

        func hasValidTiming(from start: Date) -> Bool {
            reading.date.timeIntervalSince1970.isFinite && reading.date >= start && hertz.isFinite && hertz > 0
        }
    }

    /// Assembles complete sessions, refusing any session that lacks a state or voltage samples, or has invalid timing.
    static func process(_ groups: [InputGroup]) throws -> [Self] {
        try sorted(Dictionary(grouping: groups, by: \.identifier).flatMap { try assemble($0, from: $1, requiresEnd: true) })
    }

    /// Assembles every usable session: one without its end state is kept, and one without its begin or active state or
    /// voltage samples, or with invalid timing, is skipped.
    static func processLeniently(_ groups: [InputGroup]) -> [Self] {
        sorted(Dictionary(grouping: groups, by: \.identifier).flatMap { (try? assemble($0, from: $1, requiresEnd: false)) ?? [] })
    }

    /// The one order of assembled sessions: by start date, then by session identifier. Sorting is stable, so the runs of one
    /// session that start together keep their order.
    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        (lhs.startDate, lhs.sessionIdentifier) < (rhs.startDate, rhs.sessionIdentifier)
    }

    private static func sorted(_ sessions: [Self]) -> [Self] {
        sessions.sorted(by: precedes)
    }

    /// One ECG for each run of the session's voltages with the same state, frequency, lead and guidance.
    ///
    /// - Note: We don't know whether a session with more than one run ever occurs; none has been observed. SensorKit's types
    ///   allow it, since every sample states its own frequency, lead and session, and a begin or end sample can have voltages.
    ///   A lead that changes seems impossible with an Apple Watch, whose two leads are the same signal with opposite signs.
    ///   The split only makes sure that such a session wouldn't be lost, or be stated with facts that don't hold for all of it.
    private static func assemble(_ identifier: String, from groups: [InputGroup], requiresEnd: Bool) throws -> [Self] {
        let states = Set(groups.map(\.state))
        guard states.isSuperset(of: requiresEnd ? [.begin, .active, .end] : [.begin, .active]),
              let start = groups.lazy.filter({ $0.state == .begin }).flatMap(\.readings).map(\.date).min() else {
            throw ProcessingError.incompleteSession
        }
        let readings = groups.flatMap { group in
            group.readings.lazy.filter { !$0.samples.isEmpty }.map { VoltageReading(state: group.state, guidance: group.guidance, reading: $0) }
        }
        guard !readings.isEmpty else {
            throw ProcessingError.incompleteSession
        }
        guard start.timeIntervalSince1970.isFinite, readings.allSatisfy({ $0.hasValidTiming(from: start) }) else {
            throw ProcessingError.invalidTiming
        }
        return try runs(of: readings).enumerated().map { index, run in
            let startDate = index == 0 ? start : run[0].reading.date
            return Self(
                startDate: startDate,
                sessionIdentifier: identifier,
                sessionStates: Array(states),
                frequency: run[0].reading.frequency,
                lead: run[0].reading.lead,
                guidance: run[0].guidance,
                batches: run.map { Batch(offset: $0.reading.date.timeIntervalSince(startDate), samples: $0.reading.samples) }
            )
        }
    }

    /// The longest runs of consecutive readings with the same facts, each with ascending dates.
    private static func runs(of readings: [VoltageReading]) throws -> [[VoltageReading]] {
        var runs: [[VoltageReading]] = []
        for reading in readings.sorted(by: VoltageReading.precedes) {
            if let previous = runs.last?.last, previous.hasSameFacts(as: reading) {
                guard previous.reading.date < reading.reading.date else {
                    throw ProcessingError.invalidTiming
                }
                runs[runs.endIndex - 1].append(reading)
            } else {
                runs.append([reading])
            }
        }
        return runs
    }
}
