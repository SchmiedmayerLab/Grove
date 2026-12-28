//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRScheduler


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskTile {
    /// What a tile shows about an occurrence. It can depend on the time.
    enum Status: Hashable {
        /// The user can complete the occurrence, now or later.
        case open(isAllowedNow: Bool)
        /// The user hasn't completed the occurrence, and can't do so any more.
        case missed
        /// The user can take the completion back if they can complete the occurrence again afterwards. Only the app knows what belongs to a result.
        case done(canBeUndone: Bool)
        case skipped
        case failed

        init(of occurrence: TaskOccurrence, at now: Date, in timeZone: TimeZone) {
            let isAllowedNow = occurrence.completionPolicy.allowsCompletion(of: occurrence, at: now, in: timeZone)
            switch occurrence.state {
            case .open:
                // Every policy allows the start, or something before it. So nothing that isn't allowed after the start will be allowed later.
                self = isAllowedNow || now < occurrence.start(in: timeZone) ? .open(isAllowedNow: isAllowedNow) : .missed
            case .done:
                self = .done(canBeUndone: isAllowedNow && occurrence.isOpenIfUndone && occurrence.completions.allSatisfy(\.results.isEmpty))
            case .skipped:
                self = .skipped
            case .failed:
                self = .failed
            }
        }

        /// The next point in time at which the status of an occurrence can change by itself.
        static func nextChange(of occurrence: TaskOccurrence, after now: Date, in timeZone: TimeZone) -> Date? {
            let changes = [
                timeZone.start(of: occurrence.date),
                occurrence.start(in: timeZone),
                occurrence.end(in: timeZone),
                timeZone.start(of: occurrence.date.adding(days: 1))
            ]
            return changes.filter { $0 > now }.min()
        }
    }
}
