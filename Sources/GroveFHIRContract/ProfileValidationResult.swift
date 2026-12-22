//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// The result of inspecting the original FHIR JSON against the native profile checks.
public struct ProfileValidationResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case valid
        case invalid
        case indeterminate
    }
    public let outcome: Outcome
    public let diagnostics: [ProducerDiagnostic]
    init(errors: [ProducerDiagnostic], unresolved: [ProducerDiagnostic]) {
        outcome = !errors.isEmpty ? .invalid : unresolved.isEmpty ? .valid : .indeterminate
        diagnostics = errors + unresolved
    }
}
