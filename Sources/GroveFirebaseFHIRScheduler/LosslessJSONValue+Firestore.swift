//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import CoreFoundation
import FirebaseFirestore
import GroveFHIRContract


/// A value that JSON or Firestore can't store.
struct UnsupportedValue: Error {
    let reason: String
}


extension LosslessJSONValue {
    /// The fields of a Firestore document that contains this resource.
    var firestoreFields: [String: Any] {
        get throws {
            guard case .object(let members) = self else {
                throw UnsupportedValue(reason: "A resource has to be a JSON object.")
            }
            return try members.mapValues { try $0.firestoreValue }
        }
    }

    /// The value that Firestore stores. A number is stored as an integer or a `Double`. Its value is kept, but not how it is written.
    private var firestoreValue: Any {
        get throws {
            switch self {
            case .object(let members):
                return try members.mapValues { try $0.firestoreValue }
            case .array(let elements):
                return try elements.map { element in
                    guard case .array = element else {
                        return try element.firestoreValue
                    }
                    throw UnsupportedValue(reason: "Firestore can't store a list in a list.")
                }
            case .string(let string):
                return string
            case .boolean(let boolean):
                return boolean
            case .null:
                return NSNull()
            case .number(let digits):
                if let integer = Int64(digits) {
                    return integer
                }
                // Firestore has no decimal numbers, and FHIR doesn't allow rounding.
                guard let double = Double(digits), double.isFinite, isKept(as: .number(double.description)) else {
                    throw UnsupportedValue(reason: "Firestore can't store the number \(digits) exactly.")
                }
                return double
            }
        }
    }

    /// Reads a value from a Firestore document.
    init(firestoreValue value: Any) throws(UnsupportedValue) {
        switch value {
        case is NSNull:
            self = .null
        case let string as String:
            self = .string(string)
        case let number as NSNumber:
            try self.init(firestoreNumber: number)
        case let elements as [Any]:
            var array: [LosslessJSONValue] = []
            for element in elements {
                array.append(try LosslessJSONValue(firestoreValue: element))
            }
            self = .array(array)
        case let members as [String: Any]:
            var object: [String: LosslessJSONValue] = [:]
            for (name, member) in members {
                object[name] = try LosslessJSONValue(firestoreValue: member)
            }
            self = .object(object)
        default:
            throw UnsupportedValue(reason: "It contains a value of the type \(type(of: value)), which FHIR doesn't have.")
        }
    }

    /// Reads a number or a boolean, which Firestore also returns as a number.
    private init(firestoreNumber number: NSNumber) throws(UnsupportedValue) {
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            self = .boolean(number.boolValue)
        } else if CFNumberIsFloatType(number) {
            guard number.doubleValue.isFinite else {
                throw UnsupportedValue(reason: "It contains the number \(number), which JSON doesn't have.")
            }
            self = .number(number.doubleValue.description)
        } else {
            self = .number(number.int64Value.description)
        }
    }

    /// Reads a value from a Firestore document, and leaves out everything that JSON doesn't have.
    init(readableFirestoreValue value: Any) {
        switch value {
        case let elements as [Any]:
            self = .array(elements.map(LosslessJSONValue.init(readableFirestoreValue:)))
        case let members as [String: Any]:
            self = .object(members.mapValues(LosslessJSONValue.init(readableFirestoreValue:)))
        default:
            self = (try? LosslessJSONValue(firestoreValue: value)) ?? .null
        }
    }

    /// The fields that have to be updated in a Firestore document so that it contains another form of this resource. Lists are replaced as a whole.
    ///
    /// The new form has to contain all fields of this one.
    func firestoreUpdates(to updated: LosslessJSONValue) throws -> [FieldPath: Any] {
        try updates(to: updated, at: [])
    }

    private func updates(to updated: LosslessJSONValue, at path: [String]) throws -> [FieldPath: Any] {
        guard self != updated else {
            return [:]
        }
        guard case .object(let members) = self, case .object(let updatedMembers) = updated else {
            return [FieldPath(path): try updated.firestoreValue]
        }
        var updates: [FieldPath: Any] = [:]
        for (name, updatedMember) in updatedMembers {
            let path = path + [name]
            if let member = members[name] {
                updates.merge(try member.updates(to: updatedMember, at: path)) { $1 }
            } else {
                updates[FieldPath(path)] = try updatedMember.firestoreValue
            }
        }
        return updates
    }
}
