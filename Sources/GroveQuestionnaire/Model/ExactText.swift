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
///
/// The hash is computed once, when the key is made, so that a set or dictionary that grows rehashes a long key without
/// reading its text again: reading it is charged once, where the key is made.
package struct ExactText: Hashable, Sendable {
    private let bytes: [UInt8]
    private let hash: Int

    package init(_ text: String) {
        bytes = Array(text.utf8)
        var hasher = Hasher()
        hasher.combine(bytes)
        hash = hasher.finalize()
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hash == rhs.hash && lhs.bytes == rhs.bytes
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(hash)
    }
}
