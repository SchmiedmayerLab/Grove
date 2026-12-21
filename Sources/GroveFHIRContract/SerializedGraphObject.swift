//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

/// The literal object view used by received graph preflight.
struct SerializedGraphObject {
    // Keep substantially below the scanner and Foundation boundary. Deeper documents use the signed preflight.
    static let maximumContainerDepth = 128

    private let members: [String: LosslessJSONValue]

    private static func walkOriginal(_ value: LosslessJSONValue, visit: (Self) throws -> Void) throws {
        switch value {
        case .object(let members):
            try visit(Self(members: members))
            for child in members.values { try walkOriginal(child, visit: visit) }
        case .array(let array):
            for child in array { try walkOriginal(child, visit: visit) }
        default:
            break
        }
    }

    /// The strict scanner has already checked syntax and limits. The fast path is restricted to ordinary
    /// literal values for which Foundation's additional input parse has no representation ambiguity.
    /// Other documents still take the original Foundation preflight, including its error precedence.
    static func literalBundle(_ value: LosslessJSONValue) -> Self? {
        guard let root = value.object, let entries = root["entry"]?.array, !entries.isEmpty,
              entries.allSatisfy({ $0.object?["resource"]?.object?["resourceType"]?.string != nil }),
              literalValues(value) else { return nil }
        return Self(members: root)
    }

    private static func literalValues(_ value: LosslessJSONValue) -> Bool {
        switch value {
        case .object(let members):
            return literalMembers(members) && members.keys.allSatisfy(literalText) && members.values.allSatisfy(literalValues)
        case .array(let array):
            return array.allSatisfy(literalValues)
        case .string(let text):
            return literalText(text)
        case .number(let lexeme):
            return literalNumber(lexeme)
        case .boolean, .null:
            return true
        }
    }

    private static func literalText(_ text: String) -> Bool {
        text.utf8.allSatisfy { (32...126).contains($0) }
    }

    private static func literalMembers(_ members: [String: LosslessJSONValue]) -> Bool {
        // Array casts in Foundation are all-or-nothing. Keep unusual consulted shapes there.
        if let reference = members["reference"], reference.string == nil {
            return false
        }
        if let coding = members["coding"], coding.array?.allSatisfy({ $0.object != nil }) != true {
            return false
        }
        if let target = members["target"], target.array?.allSatisfy({ $0.object != nil }) != true {
            return false
        }
        if let meta = members["meta"] {
            guard let object = meta.object else {
                return false
            }
            if let profile = object["profile"], profile.array?.allSatisfy({ $0.string != nil }) != true {
                return false
            }
        }
        return true
    }

    private static func literalNumber(_ lexeme: String) -> Bool {
        // Ordinary decimal tokens are safe to parse in Foundation. Large, exponent or very precise tokens
        // take its old path. This is a fast-path criterion, not a FHIR numeric value limit.
        var digits = 0
        for byte in lexeme.utf8 {
            if (48...57).contains(byte) {
                digits += 1
                if digits > 15 {
                    return false
                }
            } else if byte != 45, byte != 46 {
                return false
            }
        }
        return true
    }


    func contains(_ key: String) -> Bool {
        members[key] != nil
    }

    func string(_ key: String) -> String? {
        members[key]?.string
    }

    func strings(_ key: String) -> [String]? { // swiftlint:disable:this discouraged_optional_collection
        guard let array = members[key]?.array else {
            return nil
        }
        let strings = array.compactMap(\.string)
        return strings.count == array.count ? strings : nil
    }

    func object(_ key: String) -> Self? {
        members[key]?.object.map(Self.init(members:))
    }

    func objects(_ key: String) -> [Self]? { // swiftlint:disable:this discouraged_optional_collection
        guard let array = members[key]?.array else {
            return nil
        }
        let objects = array.compactMap(\.object)
        return objects.count == array.count ? objects.map(Self.init(members:)) : nil
    }

    func walkObjects(_ visit: (Self) throws -> Void) throws {
        try Self.walkOriginal(.object(members), visit: visit)
    }
}
