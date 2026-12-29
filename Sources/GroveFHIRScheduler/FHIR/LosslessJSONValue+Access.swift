//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import GroveFHIRContract


extension LosslessJSONValue {
    /// The text of a string.
    package var text: String? {
        if case .string(let string) = self { string } else { nil }
    }

    /// The elements of an array, or an empty array for other values.
    package var elements: [LosslessJSONValue] {
        if case .array(let elements) = self { elements } else { [] }
    }

    /// The member of an object. Setting a member of something that isn't an object turns it into one.
    package subscript(name: String) -> LosslessJSONValue? {
        get {
            if case .object(let members) = self { members[name] } else { nil }
        }
        set {
            var members: [String: LosslessJSONValue] = if case .object(let members) = self { members } else { [:] }
            members[name] = newValue
            self = .object(members)
        }
    }
}
