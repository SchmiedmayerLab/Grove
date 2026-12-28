//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Identifies a task across all its versions and on all devices.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskIdentifier: Hashable, Sendable, CustomStringConvertible {
    /// The URL that says who assigned the value, for example the app.
    public let system: String
    /// The value, which is unique within the system.
    public let value: String

    public var description: String {
        system + "|" + value
    }

    /// Creates a task identifier.
    ///
    /// - Parameters:
    ///   - system: The URL that says who assigned the value.
    ///   - value: The value, which is unique within the system.
    package init(system: String, value: String) {
        self.system = system
        self.value = value
    }

    /// Whether a system or a value only contains ASCII characters without spaces, because platforms compare others differently.
    static func isValid(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskIdentifier: Comparable {
    public static func < (lhs: TaskIdentifier, rhs: TaskIdentifier) -> Bool {
        lhs.system == rhs.system ? lhs.value.isOrderedBefore(rhs.value) : lhs.system.isOrderedBefore(rhs.system)
    }
}


extension String {
    /// Compares character by character, by the characters' numbers and independent of the language.
    func isOrderedBefore(_ other: String) -> Bool {
        unicodeScalars.lexicographicallyPrecedes(other.unicodeScalars)
    }
}
