//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// Checks retained grammar literal tokens before interpreting them as scalar values.
enum FHIRPathLiteralToken {
    static func decimal(_ text: String) throws -> Decimal {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), value.isFinite else {
            throw FHIRPathEvaluationError.malformedExpression("invalid or unrepresentable number token")
        }
        return value
    }

    static func validateString(_ text: String) throws {
        let scalars = text.unicodeScalars
        guard scalars.count >= 2, scalars.first == "'", scalars.last == "'" else {
            throw FHIRPathEvaluationError.malformedExpression("invalid string token")
        }
        var escaped = false
        for scalar in scalars.dropFirst().dropLast() {
            try Task.checkCancellation()
            if escaped {
                // The legacy evaluator preserves unknown escapes. Static execution can only claim the
                // escapes it actually interprets, including doubled backslashes in regular expressions.
                guard ["'", "\"", "`", "/", "\\", "f", "n", "r", "t"].contains(scalar) else {
                    throw FHIRPathEvaluationError.unsupported("string literal escape")
                }
                escaped = false
            } else if scalar == "\\" {
                escaped = true
            } else if scalar == "'" {
                throw FHIRPathEvaluationError.malformedExpression("invalid string token")
            }
        }
        guard !escaped else {
            throw FHIRPathEvaluationError.malformedExpression("invalid string token")
        }
    }

    static func validateUnit(_ unit: String) throws {
        if unit.unicodeScalars.first == "'" {
            try validateString(unit)
        } else {
            let units: Set<String> = [
                "1", "year", "month", "week", "day", "hour", "minute", "second", "millisecond",
                "years", "months", "weeks", "days", "hours", "minutes", "seconds", "milliseconds"
            ]
            guard units.contains(unit) else {
                throw FHIRPathEvaluationError.malformedExpression("invalid quantity unit token")
            }
        }
    }

    static func validateTemporalShape(_ text: String) throws {
        // Exact DATETIME/TIME token shapes from the existing grammar. The value parser also checks
        // ranges and supported precision; the lexical check prevents its prefix conversions on decoded tokens.
        let time = #"[0-9]{2}(?::[0-9]{2}(?::[0-9]{2}(?:\.[0-9]+)?)?)?"#
        let date = #"[0-9]{4}(?:-[0-9]{2}(?:-[0-9]{2}(?:T(?:"# + time + #")?)?|T)?|T)?(?:Z|[+-][0-9]{2}:[0-9]{2})?"#
        let pattern = #"\A@(?:"# + date + "|T" + time + #")\z"#
        guard text.range(of: pattern, options: .regularExpression) != nil else {
            throw FHIRPathEvaluationError.malformedExpression("invalid temporal token")
        }
    }
}
