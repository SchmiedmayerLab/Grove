//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if os(iOS)
import Foundation
@testable import GroveSensorKit
import SensorKit
import Testing


@Suite
struct ECGProcessingTests {
    /// Batches of a time interval would cut the sessions that cross their edges, with and without limits.
    @Test
    func onlySampleCountBatchesWithLimitsAssembleSessions() {
        let limits = SensorKitECGProcessingLimits()
        let count = BatchSize.numberOfSamples(2)
        let interval = BatchSize.timeInterval(.seconds(60))
        #expect(count.assemblesECGSessions(within: limits) == true)
        #expect(count.assemblesECGSessions(within: nil) == false)
        #expect(interval.assemblesECGSessions(within: limits) == false)
    }

    @available(iOS 17.4, *)
    @Test(arguments: ["begin", "active", "end", "empty"])
    func incompleteSessionsRefuseTheCompleteCallback(missing: String) throws {
        let groups = Self.groups().filter { group in
            (missing != "begin" || group.state != .begin) && (missing != "active" || group.state != .active) && (missing != "end" || group.state != .end)
        }
        let input = missing == "empty" ? groups.map { group in
            SensorKitECGSession.InputGroup(
                identifier: group.identifier,
                state: group.state,
                guidance: group.guidance,
                readings: group.state == .active ? [] : group.readings
            )
        } : groups
        #expect(throws: SensorKitECGSession.ProcessingError.incompleteSession) { try SensorKitECGSession.process(input) }
    }

    @available(iOS 17.4, *)
    @Test(arguments: ["begin", "active", "empty", "duplicate-active", "duplicate-date", "before-begin", "nonfinite-frequency"])
    func timeRangeProcessingSkipsUnusableSessions(field: String) throws {
        var groups = Self.groups(changing: field)
        switch field {
        case "begin": groups.removeAll { $0.state == .begin }
        case "active": groups.removeAll { $0.state == .active }
        case "empty": groups[1] = .init(identifier: groups[1].identifier, state: .active, guidance: groups[1].guidance, readings: [])
        case "duplicate-active": groups.append(groups[1])
        default: break
        }
        let complete = Self.groups(changing: "").map { group in
            SensorKitECGSession.InputGroup(identifier: "complete-session", state: group.state, guidance: group.guidance, readings: group.readings)
        }
        #expect(SensorKitECGSession.processLeniently(groups + complete) == (try SensorKitECGSession.process(complete)))
    }

    @available(iOS 17.4, *)
    @Test
    func timeRangeProcessingKeepsASessionWithoutItsEndState() throws {
        let groups = Self.groups().filter { $0.state != .end }
        let session = try #require(SensorKitECGSession.processLeniently(groups).first)
        let complete = try #require(SensorKitECGSession.process(Self.groups()).first)
        #expect(session.sessionStates == [.begin, .active])
        #expect(session.batches == complete.batches)
        #expect(session.startDate == complete.startDate)
    }

    @available(iOS 17.4, *)
    @Test(arguments: ["duplicate-active", "duplicate-date", "before-begin", "nonfinite-frequency"])
    func invalidTimingCannotBecomeAnAcknowledgedSession(field: String) throws {
        var groups = Self.groups(changing: field)
        if field == "duplicate-active" { groups.append(groups[1]) }
        #expect(throws: SensorKitECGSession.ProcessingError.invalidTiming) { try SensorKitECGSession.process(groups) }
    }

    /// Every voltage is kept, each in an ECG that states the facts it was recorded with.
    @available(iOS 17.4, *)
    @Test(arguments: ["frequency", "lead", "guidance"])
    func aFactThatChangesSplitsTheSession(field: String) throws {
        let groups = Self.groups(changing: field)
        let sessions = SensorKitECGSession.processLeniently(groups)
        #expect(sessions == (try SensorKitECGSession.process(groups)))
        #expect(sessions.map(\.startDate.timeIntervalSince1970) == [100, 101])
        #expect(sessions.map { $0.batches.map(\.offset) } == [[0], [0]])
        #expect(sessions.map(\.frequency.value) == [512, field == "frequency" ? 256 : 512])
        #expect(sessions.map(\.lead) == [.rightArmMinusLeftArm, field == "lead" ? .leftArmMinusRightArm : .rightArmMinusLeftArm])
        #expect(sessions.map(\.guidance) == [.guided, field == "guidance" ? .unguided : .guided])
        #expect(sessions.allSatisfy { $0.sessionIdentifier == "synthetic-session" && $0.sessionStates == [.begin, .active, .end] })
    }

    @available(iOS 17.4, *)
    @Test
    func aFactThatChangesBackStartsAnotherECG() throws {
        let start = Date(timeIntervalSince1970: 100)
        let leads: [SRElectrocardiogramSample.Lead] = [.rightArmMinusLeftArm, .leftArmMinusRightArm, .leftArmMinusRightArm, .rightArmMinusLeftArm]
        var groups = Self.groups()
        groups[1] = .init(identifier: groups[1].identifier, state: .active, guidance: .guided, readings: leads.enumerated().map { index, lead in
            Self.reading(at: start.addingTimeInterval(Double(index)), lead: lead)
        })
        let sessions = try SensorKitECGSession.process(groups)
        #expect(sessions.map(\.lead) == [.rightArmMinusLeftArm, .leftArmMinusRightArm, .rightArmMinusLeftArm])
        #expect(sessions.map(\.startDate.timeIntervalSince1970) == [100, 101, 103])
        #expect(sessions.map { $0.batches.map(\.offset) } == [[0], [0, 1], [0]])
    }

    @available(iOS 17.4, *)
    @Test
    func voltagesOfTheBeginAndEndStatesDoNotCostTheActiveOnes() throws {
        let start = Date(timeIntervalSince1970: 100)
        var groups = Self.groups()
        groups[0] = .init(identifier: groups[0].identifier, state: .begin, guidance: .guided, readings: [Self.reading(at: start, count: 2)])
        groups[2] = .init(
            identifier: groups[2].identifier, state: .end, guidance: .guided, readings: [Self.reading(at: start.addingTimeInterval(2), count: 3)]
        )
        let sessions = SensorKitECGSession.processLeniently(groups)
        // The begin state's voltages and the active state's first one start together; the states keep them apart and in order.
        #expect(sessions.map(\.startDate.timeIntervalSince1970) == [100, 100, 102])
        #expect(sessions.map { $0.batches.map(\.samples.count) } == [[2], [1, 1], [3]])
        #expect(sessions[1].batches == (try SensorKitECGSession.process(Self.groups()).first?.batches))
        #expect(SensorKitECGSession.processLeniently(groups.reversed()) == sessions)
    }

    @available(iOS 17.4, *)
    @Test(arguments: ["", " "])
    func aBlankIdentifierDoesNotCostTheSession(identifier: String) throws {
        let groups = Self.groups().map { group in
            SensorKitECGSession.InputGroup(identifier: identifier, state: group.state, guidance: group.guidance, readings: group.readings)
        }
        let session = try #require(SensorKitECGSession.processLeniently(groups).first)
        #expect(session.sessionIdentifier == identifier)
        #expect(session.batches == (try SensorKitECGSession.process(Self.groups()).first?.batches))
    }

    @available(iOS 17.4, *)
    @Test
    func outOfOrderReadingsKeepEverySampleInDeterministicOrder() throws {
        let first = try #require(SensorKitECGSession.process(Self.groups()).first)
        let reversed = Self.groups().reversed().map { group in
            SensorKitECGSession.InputGroup(
                identifier: group.identifier, state: group.state, guidance: group.guidance, readings: Array(group.readings.reversed())
            )
        }
        let replay = try #require(SensorKitECGSession.process(reversed).first)
        #expect(first == replay)
        #expect(first.batches.map(\.offset) == [0, 1])
        #expect(first.batches.map { $0.samples.count } == [1, 1])
    }
}


extension ECGProcessingTests {
    @available(iOS 17.4, *)
    static func groups(changing field: String = "") -> [SensorKitECGSession.InputGroup] {
        let start = Date(timeIntervalSince1970: 100)
        func reading(_ index: Int, active: Bool) -> SensorKitECGSession.InputReading {
            let frequency = field == "nonfinite-frequency" ? Double.infinity : field == "frequency" && index == 1 ? 256.0 : 512.0
            let offset = field == "duplicate-date" ? 0.0 : field == "before-begin" ? -1.0 : Double(index)
            return .init(
                date: active ? start.addingTimeInterval(offset) : start,
                frequency: Measurement(value: frequency, unit: .hertz),
                lead: field == "lead" && index == 1 ? .leftArmMinusRightArm : .rightArmMinusLeftArm,
                samples: active ? [.init(flags: [], voltage: Measurement(value: 1, unit: .microvolts))] : []
            )
        }
        // SensorKit states guidance per session object, so a changed guidance is a second object of the active state.
        let active: [SensorKitECGSession.InputGroup] = field == "guidance" ? [
            .init(identifier: "synthetic-session", state: .active, guidance: .guided, readings: [reading(0, active: true)]),
            .init(identifier: "synthetic-session", state: .active, guidance: .unguided, readings: [reading(1, active: true)])
        ] : [
            .init(identifier: "synthetic-session", state: .active, guidance: .guided, readings: [reading(0, active: true), reading(1, active: true)])
        ]
        return [
            .init(identifier: "synthetic-session", state: .begin, guidance: .guided, readings: [reading(0, active: false)])
        ] + active + [
            .init(identifier: "synthetic-session", state: .end, guidance: .guided, readings: [])
        ]
    }

    @available(iOS 17.4, *)
    private static func reading(
        at date: Date,
        lead: SRElectrocardiogramSample.Lead = .rightArmMinusLeftArm,
        count: Int = 1
    ) -> SensorKitECGSession.InputReading {
        .init(
            date: date,
            frequency: Measurement(value: 512, unit: .hertz),
            lead: lead,
            samples: Array(repeating: .init(flags: [], voltage: Measurement(value: 1, unit: .microvolts)), count: count)
        )
    }
}
#endif
