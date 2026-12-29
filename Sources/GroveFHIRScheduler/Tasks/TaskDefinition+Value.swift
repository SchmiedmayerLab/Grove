//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


public import Foundation
import GroveFHIRContract


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// One of the values in a task's ``UserInfo-swift.struct``.
    ///
    /// Texts, numbers, and `true` or `false` are stored as FHIR values of their own, so all platforms and servers can read them. Everything else is JSON.
    ///
    /// Two values are the same if they mean the same. The order of the names in a JSON object doesn't matter, and neither does whether a number is written as
    /// 3 or as 3.0. Texts are compared character by character.
    public enum Value: Sendable {
        case string(String)
        case integer(Int)
        case decimal(Decimal)
        case boolean(Bool)
        /// Anything else, such as an object or a list, as a JSON text.
        case json(String)

        /// The text, if this is one.
        public var string: String? {
            if case .string(let value) = self { value } else { nil }
        }

        /// The number, if it is a whole one that fits into an `Int` on this device.
        public var integer: Int? {
            switch self {
            case .integer(let value): value
            case .decimal(let value): Int(value.description)
            default: nil
            }
        }

        /// The number, whether it is a whole one or not.
        public var decimal: Decimal? {
            switch self {
            case .integer(let value): Decimal(value)
            case .decimal(let value): value
            default: nil
            }
        }

        /// The value, if this is `true` or `false`.
        public var boolean: Bool? { // swiftlint:disable:this discouraged_optional_boolean
            if case .boolean(let value) = self { value } else { nil }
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


// MARK: Meaning

@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Value {
    /// What the value means, or `nil` if it is no number or no valid JSON.
    var meaning: LosslessJSONValue? {
        switch self {
        case .string(let value): .string(value)
        case .integer(let value): .number(value.description)
        case .decimal(let value): value.isFinite ? .number(value.description) : nil
        case .boolean(let value): .boolean(value)
        case .json(let text): try? LosslessJSONValue(parsing: Data(text.utf8), allowsAnyMemberName: true)
        }
    }

    /// The simplest value with this meaning. JSON is only used if there is no other way to express it.
    init(_ meaning: LosslessJSONValue) {
        switch meaning {
        case .string(let value):
            self = .string(value)
        case .boolean(let value):
            self = .boolean(value)
        case .number(let digits):
            guard let value = Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX")), value.isFinite,
                  meaning.isKept(as: .number(value.description)) else {
                self = .json(digits)
                return
            }
            self = Int(value.description).map { .integer($0) } ?? .decimal(value)
        case .object, .array, .null:
            self = .json(String(decoding: meaning.canonicalBytes(), as: UTF8.self))
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Value: Hashable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        if let lhs = lhs.meaning, let rhs = rhs.meaning {
            return lhs.isKept(as: rhs)
        }
        // It can't be stored, but it still has to be the same as itself.
        return switch (lhs, rhs) {
        case let (.json(lhs), .json(rhs)): lhs == rhs
        case let (.decimal(lhs), .decimal(rhs)): lhs == rhs
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch meaning {
        case .string(let value): hasher.combine(value)
        case .boolean(let value): hasher.combine(value)
        // A number can be written in several ways, but they all have the same nearest `Double`.
        case .number(let digits): hasher.combine(Double(digits))
        case .object, .array, .null, nil: hasher.combine(0)
        }
    }
}
