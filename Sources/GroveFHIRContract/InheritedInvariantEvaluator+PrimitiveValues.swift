//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension InheritedInvariantEvaluator.Arm {
    /// A bounded lexical subset establishes an actual typed value; other representations defer.
    func provedPrimitiveValue(_ value: LosslessJSONValue) -> Bool {
        guard member.wireKind.matches(value) else {
            return false
        }
        switch typeCode {
        case "boolean":
            return true
        case "integer", "unsignedInt", "positiveInt":
            return provedInteger(value)
        case "decimal":
            guard case .number(let lexeme) = value, lexeme.utf8.prefix(65).count <= 64 else {
                return false
            }
            return lexeme.utf8.allSatisfy { (48...57).contains($0) || $0 == 45 || $0 == 46 }
        default:
            guard let text = value.string else {
                return false
            }
            return provedString(text)
        }
    }

    private func provedInteger(_ value: LosslessJSONValue) -> Bool {
        guard case .number(let lexeme) = value, lexeme.utf8.prefix(12).count <= 11,
              let integer = Int32(lexeme) else {
            return false
        }
        if typeCode == "integer" {
            return true
        }
        return !lexeme.hasPrefix("-") && (typeCode == "positiveInt" ? integer > 0 : integer >= 0)
    }

    private func provedString(_ value: String) -> Bool {
        if typeCode == "dateTime" || typeCode == "instant" {
            guard case .exact = WrittenFHIRInstant.parse(value) else {
                return false
            }
            return true
        }
        guard value.utf8.prefix(4097).count <= 4096, !value.isEmpty else {
            return false
        }
        switch typeCode {
        case "id":
            return value.utf8.prefix(65).count <= 64 && value.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
            }
        case "code":
            return value.utf8.allSatisfy { (33...126).contains($0) }
        case "uri", "url", "canonical":
            // A plain absolute HTTP(S) URI is an unambiguous supported literal subset.
            return InheritedInvariantEvaluator.literalAbsoluteURL(value)
        case "string", "markdown":
            return value.unicodeScalars.allSatisfy {
                let code = $0.value
                return code == 9 || code == 10 || code == 13 || code == 32
                    || (code > 32 && !(0x7F...0x9F).contains(code) && !$0.properties.isWhitespace && code != 0xFFFE && code != 0xFFFF)
            }
        default:
            return false
        }
    }
}
