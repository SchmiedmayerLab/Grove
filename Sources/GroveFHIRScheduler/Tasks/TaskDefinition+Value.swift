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
    /// Something that an app has attached to a task. All platforms and servers can read it.
    ///
    /// ```swift
    /// TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .daily(), values: ["device": "cuff", "attempts": 3])
    ///
    /// if occurrence.version?.values["device"] == "cuff" {
    ///     // ...
    /// }
    /// ```
    public enum Value: Sendable {
        /// A text, which can't be empty.
        case string(String)
        /// A whole number between -2,147,483,648 and 2,147,483,647.
        case integer(Int)
        /// A number with up to 15 digits. It is never the same as an ``integer(_:)``.
        case decimal(Decimal)
        case boolean(Bool)

        /// The text, if this is one.
        public var string: String? {
            if case .string(let value) = self { value } else { nil }
        }

        /// The number, if this is a whole one.
        public var integer: Int? {
            if case .integer(let value) = self { value } else { nil }
        }

        /// The number, if this is a decimal one.
        public var decimal: Decimal? {
            if case .decimal(let value) = self { value } else { nil }
        }

        /// The value, if this is `true` or `false`.
        public var boolean: Bool? { // swiftlint:disable:this discouraged_optional_boolean
            if case .boolean(let value) = self { value } else { nil }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Value: Hashable {
    /// Texts are compared character by character, as on all platforms.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.string(lhs), .string(rhs)): lhs.unicodeScalars.elementsEqual(rhs.unicodeScalars)
        case let (.integer(lhs), .integer(rhs)): lhs == rhs
        case let (.decimal(lhs), .decimal(rhs)): lhs == rhs
        case let (.boolean(lhs), .boolean(rhs)): lhs == rhs
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .string(let value): hasher.combine(value)
        case .integer(let value): hasher.combine(value)
        case .decimal(let value): hasher.combine(value)
        case .boolean(let value): hasher.combine(value)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Value: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral {
    public init(stringLiteral value: String) {
        self = .string(value)
    }

    public init(integerLiteral value: Int) {
        self = .integer(value)
    }

    /// Creates a decimal number that is written with the same digits, such as 0.1.
    public init(floatLiteral value: Double) {
        self = .decimal(Decimal(string: value.description, locale: Locale(identifier: "en_US_POSIX")) ?? .nan)
    }

    public init(booleanLiteral value: Bool) {
        self = .boolean(value)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Value {
    /// The reason why the value can't be stored, if there is one.
    var problem: String? {
        switch self {
        case .string(let value) where value.isEmpty:
            "is an empty text"
        case .integer(let value) where Int32(exactly: value) == nil:
            "is a whole number that is too large for FHIR"
        case .decimal(let value) where !value.isFinite || value.numberOfDigits > 15:
            // Firestore stores a double, which keeps 15 digits.
            "is a number with more than 15 digits"
        default:
            nil
        }
    }
}


extension Decimal {
    /// The number of digits without zeros at the beginning and at the end.
    fileprivate var numberOfDigits: Int {
        let digits = significand.description.filter(\.isNumber)
        return digits.reversed().drop { $0 == "0" }.count
    }
}
