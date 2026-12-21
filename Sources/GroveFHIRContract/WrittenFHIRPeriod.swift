//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// The signed source-time policy compares two complete written bounds. Partial and extension-only bounds
/// retain their ordinary FHIR obligations. A full but uncomparable pair fails the source policy.
struct WrittenFHIRPeriod {
    let startText: String?
    let endText: String?
    let start: WrittenFHIRInstant.ParseResult
    let end: WrittenFHIRInstant.ParseResult

    init(_ period: LosslessJSONValue?) {
        startText = period?.object?["start"]?.string
        endText = period?.object?["end"]?.string
        start = WrittenFHIRInstant.parse(startText)
        end = WrittenFHIRInstant.parse(endText)
    }

    func diagnostics(strict: Bool, location: String) -> [ProducerDiagnostic] {
        guard startText?.utf8.contains(84) == true, endText?.utf8.contains(84) == true else {
            return []
        }
        guard case .exact(let start) = start, case .exact(let end) = end else {
            return [
                ProducerDiagnostic(
                    code: "profile.period-precision",
                    reason: "Both full source Period bounds must be exactly comparable",
                    location: location
                )
            ]
        }
        var result: [ProducerDiagnostic] = []
        if end < start {
            result.append(ProducerDiagnostic(code: "per-1", reason: "The end must be at or after the start", location: location))
        }
        if strict && !(start < end) {
            result.append(ProducerDiagnostic(code: "grove-step-count-period-1", reason: "Step count requires end after start", location: location))
        }
        return result
    }
}
