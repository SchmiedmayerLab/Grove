//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import enum ModelsR4.ResourceType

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
        case "dateTime", "instant":
            guard let text = value.string, text.utf8.prefix(4097).count <= 4096 else {
                return false
            }
            if case .exact = WrittenFHIRInstant.parse(text) {
                return true
            }
            return false
        default:
            guard let text = value.string else {
                return false
            }
            return typeCode == "base64Binary" ? Self.canonicalBase64(text) : provedString(text)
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
        case "uri" where member.name == "type" && value.utf8.allSatisfy((0..<128).contains) && ResourceType(rawValue: value) != nil:
            // Reference.type writes a known R4 resource name as a relative URI.
            return true
        case "uri" where value.hasPrefix("urn:uuid:"):
            return value.utf8.count == 45 && UUID(uuidString: String(value.dropFirst("urn:uuid:".count))) != nil
        case "uri", "url", "canonical":
            // A plain absolute HTTP(S) URI is an unambiguous supported literal subset.
            return (value.hasPrefix("https://") || value.hasPrefix("http://"))
                && value.utf8.allSatisfy { (33...126).contains($0) } && value.count > (value.hasPrefix("https://") ? 8 : 7)
        case "string", "markdown":
            return value.unicodeScalars.allSatisfy {
                let code = $0.value
                if code < 0x7F {
                    return code >= 32 || code == 9 || code == 10 || code == 13
                }
                return code > 0x9F && !$0.properties.isWhitespace && code != 0xFFFE && code != 0xFFFF
            }
        default:
            return false
        }
    }
}
