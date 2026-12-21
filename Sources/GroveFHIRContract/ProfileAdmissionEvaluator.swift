//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// The generated traversals have at most four occurrence levels and a 4,096 occurrence budget.
/// Keep their source positions inline; materialize indices only for detailed evidence or failures.
struct AdmissionOccurrencePath {
    private var packed: UInt64 = 0
    private(set) var count = 0

    var indices: [Int] { (0..<count).map { self[$0] } }

    func appending(_ index: Int) -> Self? {
        guard count < 4, (0..<4096).contains(index) else {
            return nil
        }
        var result = self
        result.packed |= UInt64(index) << (count * 12)
        result.count += 1
        return result
    }

    subscript(position: Int) -> Int {
        Int((packed >> (position * 12)) & 0xfff)
    }
}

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
