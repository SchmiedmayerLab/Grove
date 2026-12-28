//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import Testing


/// Runs random histories of a participant with a task that follows itself, and checks that there is always exactly one to do.
///
/// The rules in "Relative schedules" in `docs/fhir-scheduler/occurrences.md` were designed with such a simulation. It leaves out what the document accepts:
/// undoing a completion, and completions that arrive late from another device.
///
/// Set `GROVE_SCHEDULER_SIMULATIONS` to run more histories than usual, and do this after every change to the rules.
@Suite
struct FollowUpSimulationTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    static var events: [FollowUpHistory.Events] {
        [[], .breaks, .otherDays, .otherTimes, [.breaks, .otherDays, .otherTimes]]
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 0..<5)
    func thereIsAlwaysOneToDo(events: Int) throws {
        for seed in 0..<max(RegistrationSimulationTests.numberOfHistories / 16, 10) {
            var history = FollowUpHistory(seed: UInt64(seed), events: Self.events[events])
            let problem = try history.firstProblem()
            #expect(problem == nil, "Seed \(seed): \(problem ?? "")\n\(history.log.joined(separator: "\n"))")
            if problem != nil {
                return
            }
        }
    }
}
