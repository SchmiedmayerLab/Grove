//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


/// Comparisons of FHIR values that the form and the rules for exported responses share, so both decide alike.
package enum FHIRComparison {
    /// Whether two texts have the same characters as written, without Unicode normalization.
    package static func isSameText(_ left: String?, _ right: String?) -> Bool {
        left.map { Array($0.utf8) } == right.map { Array($0.utf8) }
    }

    /// The order of two times within the same second, given as the digits after the decimal point.
    ///
    /// A time covers the range its digits leave open: `.5` is any time from .5 up to .6, and a time without digits the
    /// whole second. Ranges that overlap without being the same have no order, so `12:00:00` is neither before
    /// `12:00:00.5` nor equal to `12:00:00.0`.
    package static func order(ofFraction left: String, _ right: String) -> ComparisonResult? {
        guard left != right else {
            return .orderedSame
        }
        let common = min(left.count, right.count)
        let (left, right) = (left.prefix(common), right.prefix(common))
        return left == right ? nil : left < right ? .orderedAscending : .orderedDescending
    }
}
