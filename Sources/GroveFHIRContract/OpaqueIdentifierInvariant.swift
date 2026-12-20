//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// Direct specialization of the pinned Identifier.value matches() expression.
/// This proves the written syntax only. No epoch conversion or digest decoding is involved.
enum OpaqueIdentifierInvariant {
    private typealias Plans = GeneratedOpaqueIdentifierPlans

    struct OccurrenceOutcome {
        let indices: AdmissionOccurrencePath
        let passed: Bool
    }

    enum Outcome {
        case known([OccurrenceOutcome])
        case notApplicable
        case unresolved
    }

    static func fields(for profile: String) -> [Int: [Int]] {
        guard GeneratedProfileValidation.coverageSHA256 == Plans.coverage, let group = Plans.groups[profile] else {
            return [:]
        }
        return Plans.fields[group]
    }

    private static func tokenByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 65...90, 97...122, 48...57, 45, 95:
            true
        default:
            false
        }
    }

    /// The pinned Java engine uses find(). Its dollar anchor permits a single final line terminator.
    /// The inherited primitive reader already defers NEL and Unicode line and paragraph separators.
    static func matches(_ text: String) -> Bool {
        var bytes = text.utf8[...]
        if bytes.last == 10 {
            bytes = bytes.dropLast()
        }
        if bytes.last == 13 {
            bytes = bytes.dropLast()
        }
        let parts = bytes.split(separator: 58, maxSplits: 3, omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0].elementsEqual("v0".utf8),
              !parts[1].isEmpty, parts[1].allSatisfy({ $0 == 46 || tokenByte($0) }),
              let first = parts[2].first, (49...57).contains(first), parts[2].allSatisfy({ (48...57).contains($0) }),
              parts[3].count == 43 else {
            return false
        }
        return parts[3].allSatisfy(tokenByte)
    }
    /// The existing inherited selector has already proved the role and physical value path.
    /// A later unproved occurrence defers the whole rule, including any earlier outcomes.
    static func inspect(
        _ located: InheritedInvariantEvaluator.LocatedResult, root: [String: LosslessJSONValue], detailed: Bool
    ) -> Outcome {
        guard case .known(let occurrences) = located else {
            return .unresolved
        }
        guard !occurrences.isEmpty else {
            return .notApplicable
        }
        var results: [OccurrenceOutcome] = []
        for item in occurrences {
            guard item.indices.count == 2, item.indices[1] == 0,
                  item.occurrence.hasValue, let identifiers = root["identifier"]?.array, identifiers.indices.contains(item.indices[0]),
                  let value = identifiers[item.indices[0]].object?["value"]?.string else {
                return .unresolved
            }
            let passed = matches(value)
            if detailed || !passed { results.append(.init(indices: item.indices, passed: passed)) }
        }
        return .known(results)
    }

    static func collectFailures(
        _ located: InheritedInvariantEvaluator.LocatedResult,
        rules: [Int],
        root: [String: LosslessJSONValue],
        into failures: inout [AdmissionFailure]
    ) {
        guard let resourceType = root["resourceType"]?.string,
              case .known(let outcomes) = inspect(located, root: root, detailed: false) else {
            return
        }
        for rule in rules {
            guard GeneratedOpaqueIdentifierPlans.rules[rule] != nil else { continue }
            for outcome in outcomes {
                failures.append(.init(ruleID: rule, location: "\(resourceType).identifier[\(outcome.indices[0])].value", kind: .inherited))
            }
        }
    }
}

extension InheritedInvariantEvaluator.Evaluation {
    mutating func checkIdentifiers(
        _ located: InheritedInvariantEvaluator.LocatedResult,
        rules: [Int],
        profile: String,
        root: [String: LosslessJSONValue]
    ) {
        mappedIdentifiers += rules.count
        switch OpaqueIdentifierInvariant.inspect(located, root: root, detailed: true) {
        case .unresolved:
            unresolved += rules
        case .notApplicable:
            notApplicable += rules
        case .known(let outcomes):
            for id in rules {
                guard let canonical = GeneratedOpaqueIdentifierPlans.rules[id] else {
                    unresolved.append(id)
                    continue
                }
                let identity = ProfileRuleIdentity.bound(id: id, canonicalRule: canonical, canonicalProfile: profile)
                for outcome in outcomes {
                    findings.append(.init(rule: identity, occurrenceIndices: outcome.indices.indices, passed: outcome.passed))
                }
            }
        }
    }
}
