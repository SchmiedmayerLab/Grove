//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// A text as a key that equals only the same characters, as FHIR compares strings.
///
/// Swift strings are also equal when they are canonically equivalent, such as `é` and `e` with a combining accent.
package struct ExactText: Hashable, Sendable {
    private let bytes: [UInt8]

    package init(_ text: String) {
        bytes = Array(text.utf8)
    }
}
