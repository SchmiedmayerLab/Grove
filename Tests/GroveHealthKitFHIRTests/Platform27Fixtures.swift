//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

@testable import GroveHealthKitFHIR


/// The HealthKit source types of platform 27, which an earlier system, and a build with an earlier SDK, does not have.
enum Platform27Fixtures {
    /// Whether this system and this build have the platform 27 types.
    static let isAvailable: Bool = {
        #if compiler(>=6.4)
        if #available(iOS 27, macOS 27, watchOS 27, visionOS 27, *) {
            return true
        }
        #endif
        return false
    }()

    /// The platform 27 source types.
    static let types: Set<HealthKitSourceType> = [.heartRateVariabilityRMSSD, .bleedingAfterMenopause, .menopausalState]

    /// The platform 27 types that convert only where the platform has them: their rules name a platform 27 symbol.
    static let convertibleOnlyWhereAvailable: Set<HealthKitSourceType> = [.menopausalState]

    /// The measurement ids of the platform 27 types, which a reverse projection lands on.
    static let measurementIDs = Set(types.compactMap { HealthKitContentPlan[$0].entry.measurements.first?.id })

    /// Whether `identifier` names a platform 27 type this system or build does not have.
    static func isUnavailable(_ identifier: String) -> Bool {
        !isAvailable && types.contains { $0.rawValue == identifier }
    }

    /// Whether a corpus vector id, such as `quantity/<identifier>/row` or `reverse/<measurement id>`, names a platform 27
    /// type this system or build does not have.
    static func namesUnavailableType(_ id: String) -> Bool {
        !isAvailable && id.split(separator: "/").contains { segment in
            isUnavailable(String(segment)) || measurementIDs.contains(String(segment))
        }
    }
}

#endif
