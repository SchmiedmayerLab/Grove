//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation


extension StructuralRuleEvaluator {
    enum EmptyRead<Value> {
        case known(Value)
        case unresolved
    }

    struct EmptyStep: Sendable {
        let member: Int?
        let aggregate: GeneratedProfileValidation.Cardinality
        let selected: GeneratedProfileValidation.Cardinality
        let partition: Int?
        let slice: Int?
        let backingValue: Bool
    }

    enum EmptySelector: Sendable {
        case choice(String)
        case extensionURL(String)

        enum Membership {
            case member, nonmember, unresolved
        }

        func membership(_ occurrence: InheritedInvariantEvaluator.Occurrence) -> Membership {
            let actual: String?
            let expected: String
            switch self {
            case .choice(let type):
                actual = occurrence.typeCode
                expected = type
            case .extensionURL(let url):
                actual = InheritedInvariantEvaluator.extensionSliceURL(occurrence)
                expected = url
            }
            guard let actual else {
                return .unresolved
            }
            return actual.utf8.elementsEqual(expected.utf8) ? .member : .nonmember
        }
    }

    struct EmptyPartition: Sendable {
        let closed: Bool
        let selectors: [EmptySelector]

        /// Every physical occurrence must select at most one exact sibling. Unknown membership in
        /// any sibling makes the entire partition unproved.
        func classify(
            _ occurrences: [InheritedInvariantEvaluator.Occurrence], remaining: inout Int
        ) -> EmptyRead<[Int?]> {
            var matches: [Int?] = []
            for occurrence in occurrences {
                var match: Int?
                for (index, selector) in selectors.enumerated() {
                    guard remaining > 0, !Task.isCancelled else {
                        return .unresolved
                    }
                    remaining -= 1
                    switch selector.membership(occurrence) {
                    case .member:
                        guard match == nil else {
                            return .unresolved
                        }
                        match = index
                    case .nonmember:
                        continue
                    case .unresolved:
                        return .unresolved
                    }
                }
                guard !closed || match != nil else {
                    return .unresolved
                }
                matches.append(match)
            }
            return .known(matches)
        }
    }

    struct EmptyNode {
        /// Zero denotes the resource root, otherwise this is a one-based earlier node.
        let parent: Int
        let step: Int
        let passed: [Int]
        let absent: [Int]
        let populated: [Int]
    }

    struct OccurrenceCount {
        let parent: [Int]
        let count: Int
    }

    private struct EmptyPlanReader {
        let bytes: [UInt8]
        var offset = 0

        mutating func read() -> Int? {
            var value = 0
            for shift in stride(from: 0, through: 28, by: 7) {
                guard offset < bytes.count else {
                    return nil
                }
                let byte = Int(bytes[offset])
                offset += 1
                value |= (byte & 127) << shift
                if byte < 128 {
                    return value <= Int(Int32.max) && (shift == 0 || byte != 0) ? value : nil
                }
            }
            return nil
        }

        mutating func rules() -> EmptyRead<[Int]> {
            guard let count = read(), count <= bytes.count - offset else {
                return .unresolved
            }
            var values: [Int] = []
            values.reserveCapacity(count)
            for _ in 0..<count {
                guard let ruleID = read() else {
                    return .unresolved
                }
                values.append(ruleID)
            }
            return .known(values)
        }
    }

    struct EmptyEvidence {
        var findings: [StructuralProfileEvidence.Finding] = []
        var notApplicable: [Int] = []
        var mappedCount = 0

        mutating func record(
            _ node: EmptyNode, parents: [[Int]], canonicalProfile: String, accounted: inout Set<Int>
        ) {
            if !node.passed.isEmpty {
                recordBounds(
                    node.passed,
                    counts: parents.map { .init(parent: $0, count: 0) },
                    canonicalProfile: canonicalProfile,
                    accounted: &accounted
                )
            }
            for id in node.absent where accounted.insert(id).inserted {
                notApplicable.append(id)
                mappedCount += 1
            }
        }

        mutating func recordBounds(
            _ ids: [Int], counts: [OccurrenceCount], canonicalProfile: String, accounted: inout Set<Int>
        ) {
            for id in ids {
                guard let rule = GeneratedProfileValidation.emptyOccurrenceBoundRules[id], accounted.insert(id).inserted else {
                    continue
                }
                let identity = ProfileRuleIdentity.bound(id: id, canonicalRule: rule, canonicalProfile: canonicalProfile)
                for count in counts {
                    findings.append(.init(
                        rule: identity,
                        passed: true,
                        occurrenceCount: count.count,
                        parentIndices: count.parent,
                        failedOccurrenceIndices: []
                    ))
                }
                mappedCount += 1
            }
        }
    }

    static func emptyPlan(_ encoded: String) -> EmptyRead<[EmptyNode]> {
        guard encoded.utf8.count <= 512 * 1024, let data = Data(base64Encoded: encoded) else {
            return .unresolved
        }
        var reader = EmptyPlanReader(bytes: Array(data))
        guard let count = reader.read(), count <= occurrenceBudget, count <= (data.count - reader.offset) / 5 else {
            return .unresolved
        }
        var nodes: [EmptyNode] = []
        nodes.reserveCapacity(count)
        for index in 0..<count {
            guard let parent = reader.read(), parent <= index,
                  let step = reader.read(), GeneratedProfileValidation.emptyOccurrenceSteps.indices.contains(step),
                  case .known(let passed) = reader.rules(), case .known(let absent) = reader.rules(),
                  case .known(let populated) = reader.rules(), populated.count <= 2 else {
                return .unresolved
            }
            nodes.append(.init(parent: parent, step: step, passed: passed, absent: absent, populated: populated))
        }
        return reader.offset == data.count ? .known(nodes) : .unresolved
    }

    static func hasUnprovedModifierContext(_ object: [String: LosslessJSONValue]) -> Bool {
        object["modifierExtension"] != nil || object["_modifierExtension"] != nil
            || object["implicitRules"] != nil || object["_implicitRules"] != nil
    }

    // Independent bounded scan, including subtrees outside the selected member routes.
    private static func modifierContextIsKnown(_ value: LosslessJSONValue, remaining: inout Int, depth: Int = 0) -> Bool {
        guard remaining > 0, depth <= 128, !Task.isCancelled else {
            return false
        }
        remaining -= 1
        if let object = value.object {
            return !hasUnprovedModifierContext(object) && object.values.allSatisfy {
                modifierContextIsKnown($0, remaining: &remaining, depth: depth + 1)
            }
        }
        return value.array?.allSatisfy {
            modifierContextIsKnown($0, remaining: &remaining, depth: depth + 1)
        } ?? true
    }

    static func conditionalEvidence(
        root: [String: LosslessJSONValue],
        identity: [String],
        canonicalProfile: String,
        priorIDs: [Int],
        remaining: inout Int
    ) -> EmptyEvidence {
        var modifierBudget = occurrenceBudget
        guard remaining > 0, GeneratedProfileValidation.emptyOccurrenceCoverageSHA256 == GeneratedProfileValidation.coverageSHA256,
              let plan = GeneratedProfileValidation.emptyOccurrenceProfiles[identity],
              modifierContextIsKnown(.object(root), remaining: &modifierBudget) else {
            return .init()
        }
        var accounted = Set(priorIDs)
        let evidence = emptyOccurrenceEvidence(
            root: root, encoded: plan, canonicalProfile: canonicalProfile, remaining: &remaining, accounted: &accounted
        )
        return Task.isCancelled ? .init() : evidence
    }

    static func emptyOccurrenceEvidence(
        root: [String: LosslessJSONValue],
        encoded: String?,
        canonicalProfile: String,
        remaining: inout Int,
        accounted: inout Set<Int>
    ) -> EmptyEvidence {
        guard let encoded, case .known(let nodes) = emptyPlan(encoded) else {
            return .init()
        }
        var walker = EmptyWalker(root: root, remaining: remaining)
        defer { remaining = walker.remaining }
        var evidence = EmptyEvidence()
        var populated: [(ids: [Int], counts: [OccurrenceCount])] = []
        for node in nodes {
            guard walker.remaining > 0, !Task.isCancelled else {
                break
            }
            let step = GeneratedProfileValidation.emptyOccurrenceSteps[node.step]
            let state = walker.resolve(step, parent: node.parent, onPresent: node.populated.isEmpty ? nil : { counts in
                populated.append((node.populated, counts))
            })
            walker.states.append(state)
            if case .empty(let parents) = state, walker.remaining > 0 {
                evidence.record(node, parents: parents, canonicalProfile: canonicalProfile, accounted: &accounted)
            }
        }
        // Empty witnesses and earlier owners retain precedence over populated evidence.
        if !Task.isCancelled {
            for (ids, counts) in populated {
                evidence.recordBounds(ids, counts: counts, canonicalProfile: canonicalProfile, accounted: &accounted)
            }
        }
        return evidence
    }
}
