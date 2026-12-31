//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// Comparisons of FHIR values that the form and the rules for exported responses share, so both decide alike.
package enum FHIRComparison {
    /// Whether two texts have the same characters as written, without Unicode normalization.
    package static func isSameText(_ left: String?, _ right: String?) -> Bool {
        switch (left, right) {
        case let (left?, right?): left.utf8.elementsEqual(right.utf8)
        case (nil, nil): true
        default: false
        }
    }
}
