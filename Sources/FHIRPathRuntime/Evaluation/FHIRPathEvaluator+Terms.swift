//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


extension FHIRPathExpressionPlan {
    package static func unquote(_ text: String) -> String {
        var result = text
        // A leading combining mark can share a grapheme cluster with the opening quote.
        let scalars = text.unicodeScalars
        if let quote = scalars.first, quote == scalars.last, quote == "'" || quote == "`" || quote == "\"", text.utf8.count >= 2 {
            result = String(scalars.dropFirst().dropLast())
        }
        guard result.contains("\\") else {
            return result
        }
        // Scanned in one pass so that an escaped backslash cannot be re-read as the start of an escape.
        var unescaped = ""
        var characters = result.makeIterator()
        while let character = characters.next() {
            guard character == "\\", let escaped = characters.next() else {
                unescaped.append(character)
                continue
            }
            switch escaped {
            case "'", "\"", "`", "/", "\\":
                unescaped.append(escaped)
            case "r":
                unescaped.append("\r")
            case "n":
                unescaped.append("\n")
            case "t":
                unescaped.append("\t")
            case "f":
                unescaped.append("\u{0C}")
            default:
                unescaped.append(character)
                unescaped.append(escaped)
            }
        }
        return unescaped
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRPathEvaluator {
    private static func number(from text: String) throws -> FHIRPathValue {
        if let integer = Int(text), !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) {
            return .integer(integer)
        }
        return try .decimal(FHIRPathLiteralToken.decimal(text))
    }

    func evaluate(literal: FHIRPathExpressionPlan.Literal) throws -> [FHIRPathValue] {
        switch literal {
        case .empty:
            return []
        case .boolean(let value):
            return [.boolean(value)]
        case .string(let text):
            try activeRepeatBudget?.charge(text.utf8.count)
            return [.string(FHIRPathExpressionPlan.unquote(text))]
        case .number(let text):
            return try [Self.number(from: text)]
        case .temporal(let text):
            guard let value = FHIRPathValue.parseTemporal(text) else {
                let kind = text.hasPrefix("@T") ? "time" : "date"
                throw FHIRPathEvaluationError.malformedExpression("invalid \(kind) literal '\(text)'")
            }
            return [value]
        case let .quantity(numberText, unit):
            let value = try FHIRPathLiteralToken.decimal(numberText)
            try activeRepeatBudget?.charge(unit.utf8.count)
            return [.quantity(value: value, unit: FHIRPathExpressionPlan.unquote(unit))]
        }
    }
}
