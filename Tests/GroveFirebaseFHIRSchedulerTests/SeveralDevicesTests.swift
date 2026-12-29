//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRScheduler
import GroveFHIRSchedulerTesting
import Testing


@Suite(.enabled(if: FirestoreEmulator.isRunning, "These tests need the Firestore emulator."), .timeLimit(.minutes(1)))
@MainActor
struct SeveralDevicesTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    @MainActor
    private final class Phone: SeveralDevices.Device {
        private let user: String
        private let device: Device
        private var hasStarted = false
        private(set) var isOnline = true

        init(user: String) throws {
            self.user = user
            device = try Device()
        }

        func setOnline(_ isOnline: Bool) async throws {
            self.isOnline = isOnline
            if isOnline {
                try await device.goOnline()
            } else {
                try await device.goOffline()
            }
        }

        func start() async throws -> any FHIRScheduler.Backend {
            if hasStarted {
                try await device.restart(online: isOnline)
            }
            hasStarted = true
            return device.backend(for: user)
        }
    }

    /// How many histories are tested. `GROVE_SCHEDULER_SIMULATIONS` sets another number.
    nonisolated private static let numberOfHistories = ProcessInfo.processInfo.environment["GROVE_SCHEDULER_SIMULATIONS"].flatMap { UInt64($0) } ?? 12

    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test(arguments: 1...numberOfHistories)
    func devicesAgreeInTheEnd(seed: UInt64) async throws {
        let user = "random-\(UUID().uuidString)"
        try await SeveralDevices.checkRandomHistory(seed: seed, devices: [Phone(user: user), Phone(user: user), Phone(user: user)])
    }
}
