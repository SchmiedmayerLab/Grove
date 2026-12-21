//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension LosslessJSONValue {
    var object: [String: LosslessJSONValue]? { // swiftlint:disable:this discouraged_optional_collection
        if case .object(let value) = self { value } else { nil }
    }

    var array: [LosslessJSONValue]? { // swiftlint:disable:this discouraged_optional_collection
        if case .array(let value) = self { value } else { nil }
    }

    var string: String? {
        if case .string(let value) = self { value } else { nil }
    }

    func hasExactString(_ expected: String) -> Bool {
        string?.utf8.elementsEqual(expected.utf8) == true
    }

    var isLiteralCoding: Bool {
        guard let coding = object, coding["system"]?.string?.isEmpty == false, coding["code"]?.string?.isEmpty == false else {
            return false
        }
        return Set(coding.keys).isSubset(of: ["system", "code", "display"]) && coding.values.allSatisfy { $0.string?.isEmpty == false }
    }
}
