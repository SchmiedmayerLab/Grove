//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// When the user may complete an occurrence of a task.
    ///
    /// The policy is checked when the user completes something. It never hides a completion that is already stored.
    public enum CompletionPolicy: String, Hashable, Sendable, CaseIterable {
        /// The occurrence can always be completed, also before it starts.
        case anytime
        /// The occurrence can be completed on its date.
        case sameDay = "same-day"
        /// The occurrence can be completed from its start on, without an end.
        case afterStart = "after-start"
        /// The occurrence can be completed from its start until the end of its date.
        case sameDayAfterStart = "same-day-after-start"
        /// The occurrence can be completed from its start until its end.
        case during

        /// Whether an occurrence can be completed at a point in time.
        ///
        /// - Parameters:
        ///   - occurrence: The occurrence.
        ///   - now: The point in time.
        ///   - timeZone: The device's time zone.
        public func allowsCompletion(of occurrence: TaskOccurrence, at now: Date = .now, in timeZone: TimeZone = .current) -> Bool {
            lazy var isToday = LocalDate(now, in: timeZone) == occurrence.date
            lazy var hasStarted = now >= occurrence.start(in: timeZone)
            return switch self {
            case .anytime: true
            case .sameDay: isToday
            case .afterStart: hasStarted
            case .sameDayAfterStart: isToday && hasStarted
            case .during: hasStarted && now < occurrence.end(in: timeZone)
            }
        }
    }
}
