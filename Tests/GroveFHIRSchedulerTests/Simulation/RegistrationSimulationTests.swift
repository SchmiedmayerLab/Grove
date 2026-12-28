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


/// Runs random histories with several devices, app revisions, time zones and lost connections, and checks the result.
///
/// The registration rules in `docs/fhir-scheduler/behavior.md` were designed with such a simulation. Two results that the document accepts aren't
/// checked: days in the past that stay without a task because an app was out of date, and an occurrence that is open because it was undone on
/// another device while this one still showed it as done.
///
/// Set `GROVE_SCHEDULER_SIMULATIONS` to run more histories than usual, and do this after every change to the rules.
@Suite
struct RegistrationSimulationTests {
    static let numberOfHistories = ProcessInfo.processInfo.environment["GROVE_SCHEDULER_SIMULATIONS"].flatMap { Int($0) } ?? 160
    static let numberOfBatches = 8

    /// Runs a part of the histories.
    private func run(batch: Int, _ history: (UInt64) throws -> [String]) {
        for seed in stride(from: batch, to: Self.numberOfHistories, by: Self.numberOfBatches) {
            do {
                let problems = try history(UInt64(seed))
                #expect(problems.isEmpty, "Seed \(seed)")
            } catch {
                Issue.record(error, "Seed \(seed)")
            }
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 0..<numberOfBatches)
    func severalDevices(batch: Int) {
        run(batch: batch) { try RegistrationHistory(seed: $0, withServer: false).run() }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 0..<numberOfBatches)
    func severalDevicesAndAServerThatChangesTasks(batch: Int) {
        run(batch: batch) { try RegistrationHistory(seed: $0, withServer: true).run() }
    }

    /// Releases with the same revision have different translations. The devices must not change the stored text back and forth.
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 0..<numberOfBatches)
    func releasesWithOtherTexts(batch: Int) {
        run(batch: batch) { try RegistrationHistory(seed: $0, withServer: false, hasStringCatalogs: true).run() }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 0..<numberOfBatches)
    func leavingAndJoiningAgain(batch: Int) {
        run(batch: batch) { try EnrollmentHistory(seed: $0).run() }
    }
}
