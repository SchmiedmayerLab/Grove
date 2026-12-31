//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


import Foundation
import GroveFHIRContract
import GroveFoundation
import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// What an app has attached to a task, such as what it does when the user starts the task.
    ///
    /// Declare a property for everything that you attach, with the macro ``UserInfoEntry(key:)``. It can have any type that is `Codable`:
    ///
    /// ```swift
    /// extension TaskDefinition.UserInfo {
    ///     @UserInfoEntry var device: Device?
    ///     @UserInfoEntry var attempts: Int = 3
    /// }
    ///
    /// var task = TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .daily())
    /// task.userInfo.device = .cuff
    ///
    /// let device = occurrence.version?.userInfo.device
    /// ```
    ///
    /// Without a property, it works like a dictionary:
    ///
    /// ```swift
    /// task.userInfo["note"] = "After breakfast"
    /// let note = occurrence.version?.userInfo["note"]?.string
    /// ```
    ///
    /// ### How values are stored
    ///
    /// The `Codable` code of a type decides about this. A single text, number, or `true` or `false` is stored as a FHIR value of its own, so all platforms and
    /// servers can read it. This includes most enumerations, and `Date`, `URL` and `UUID`. Everything else, such as a structure or a list, is stored as JSON.
    ///
    /// The values are a part of the task, like its title. Other values need a new revision of the task set, and every version of the task contains all of them.
    /// So only attach small ones, and refer to larger ones by an id. All devices that register the same revision have to attach the same.
    ///
    /// ### Changing a type
    ///
    /// Data that is already stored has to stay readable. If a type gets another field, make it optional. A property is `nil` or has its default value if what
    /// is stored doesn't fit its type.
    public struct UserInfo: Hashable, Sendable {
        private static let logger = Logger(subsystem: "org.grovealliance.scheduler", category: "UserInfo")

        private var values: [String: Value] = [:]
        /// Why values couldn't be encoded, by their keys. Setting one can't throw an error, so registering the task does.
        private var problems: [String: String] = [:]

        /// Whether nothing is attached.
        public var isEmpty: Bool {
            values.isEmpty && problems.isEmpty
        }

        /// Attaches nothing.
        public init() {}

        /// Attaches several values at once.
        ///
        /// ```swift
        /// TaskDefinition(id: "bp", title: "Measure your blood pressure", schedule: .daily(), userInfo: .init { $0.device = .cuff })
        /// ```
        ///
        /// - Parameter attach: Sets the values.
        public init(_ attach: (inout UserInfo) throws -> Void) rethrows {
            try attach(&self)
        }

        /// The value with a key.
        ///
        /// - Parameter key: The key. It can only contain ASCII characters without spaces.
        public subscript(key: String) -> Value? {
            get {
                values[key]
            }
            set {
                values[key] = newValue
                problems[key] = nil
            }
        }

        /// The value with a key, as a certain type. ``UserInfoEntry(key:)`` uses this.
        ///
        /// It is `nil` if there is no such value, or if it doesn't fit the type.
        ///
        /// - Parameters:
        ///   - key: The key. It can only contain ASCII characters without spaces.
        ///   - type: The type of the value.
        public subscript<Content: Codable>(key: String, as type: Content.Type) -> Content? {
            get {
                do {
                    // The type can be an optional one itself, for example if it is written as `Optional<Int>`.
                    return try values[key]?.decoded(as: type).flatMap { Self.isNil($0) ? nil : $0 }
                } catch {
                    Self.logger.error("The value for '\(key)' in the user info can't be read as \(type): \(error)")
                    return nil
                }
            }
            set {
                do {
                    self[key] = try newValue.flatMap { Self.isNil($0) ? nil : try Value(encoding: $0) }
                } catch {
                    self[key] = nil
                    problems[key] = "\(error)"
                }
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.UserInfo: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, TaskDefinition.Value)...) {
        values = Dictionary(elements) { $1 }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.UserInfo: Sequence {
    /// All values with their keys, sorted by the keys.
    public func makeIterator() -> some IteratorProtocol<(key: String, value: TaskDefinition.Value)> {
        values.sorted { $0.key.isOrderedBefore($1.key) }.makeIterator()
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.UserInfo {
    /// The reason why the values can't be stored, if there is one.
    var problem: String? {
        if let key = (Array(values.keys) + problems.keys).sorted().first(where: { !TaskIdentifier.isValid($0) }) {
            "The key '\(key)' in the user info may only contain ASCII characters without spaces."
        } else if let (key, problem) = problems.min(by: { $0.key < $1.key }) {
            "The value for '\(key)' in the user info can't be encoded: \(problem)"
        } else if let (key, _) = values.filter({ $0.value.meaning == nil }).min(by: { $0.key < $1.key }) {
            "The value for '\(key)' in the user info is neither a number nor valid JSON."
        } else {
            nil
        }
    }

    /// Whether something is an optional value without content. This can't be seen from its type if that has been given a name, for example.
    fileprivate static func isNil(_ content: some Any) -> Bool {
        func isNil(_ optional: some AnyOptional) -> Bool {
            optional.unwrappedOptional == nil
        }
        return (content as? any AnyOptional).map { isNil($0) } ?? false
    }
}


// MARK: Custom types

@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Value {
    /// - Parameter content: Anything that is `Codable`. Dates become texts in the form of ISO 8601, because all platforms can read these.
    fileprivate init(encoding content: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            // This fails for a date that isn't within the years 1 to 9999.
            try container.encode(ExchangeInstant.fhirDateTime(date).description)
        }
        self.init(try LosslessJSONValue(parsing: encoder.encode(content), allowsAnyMemberName: true))
    }

    fileprivate func decoded<Content: Decodable>(as type: Content.Type) throws -> Content? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            // FHIRModels calculates a wrong time if there are too many digits. No platform writes more than nanoseconds.
            guard text.utf8.count <= "2027-01-05T09:00:00.123456789+01:00".utf8.count, let date = try DateTime(text).pointInTime?.date else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "This isn't a point in time in the form of ISO 8601.")
            }
            return date
        }
        return try meaning.map { try decoder.decode(type, from: $0.canonicalBytes()) }
    }
}
