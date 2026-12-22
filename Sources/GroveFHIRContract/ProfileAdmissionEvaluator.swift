//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

enum AdmissionPredicateOutcome {
    case passed, failed, unresolved
}

struct AdmissionFailure: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case structural, inherited, binding, staticInvariant, presence, clinicalPayload
    }

    let ruleID: Int
    let location: String
    let kind: Kind
}
