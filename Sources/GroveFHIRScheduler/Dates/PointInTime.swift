//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// A point in time in whole milliseconds.
///
/// Platforms keep different numbers of digits. Whole milliseconds make sure that all of them agree on which of two points in time is later.
struct PointInTime: Hashable, Comparable, Sendable {
    /// The number of milliseconds since the beginning of 1970 in UTC.
    let milliseconds: Int64

    var date: Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    static func < (lhs: PointInTime, rhs: PointInTime) -> Bool {
        lhs.milliseconds < rhs.milliseconds
    }
}
