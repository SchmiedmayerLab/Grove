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
        case typeCode(String)
        case pattern(field: String, system: String, code: String)

        func membership(_ occurrence: InheritedInvariantEvaluator.Occurrence) -> RequiredBindingEvaluator.Membership {
            switch self {
            case .choice(let type):
                guard let actual = occurrence.typeCode else {
                    return .unresolved
                }
                return actual.utf8.elementsEqual(type.utf8) ? .member : .nonmember
            case .extensionURL(let url):
                guard occurrence.representation == .object, occurrence.members["_url"] == nil,
                      let written = occurrence.members["url"]?.string, InheritedInvariantEvaluator.literalAbsoluteURL(written) else {
                    return .unresolved
                }
                return written.utf8.elementsEqual(url.utf8) ? .member : .nonmember
            case .typeCode(let type):
                let member = InheritedInvariantEvaluator.Arm(
                    name: "type", repeating: false, wireKind: .string, representation: .primitive, typeCode: "code", shape: nil
                )
                guard occurrence.representation == .object, occurrence.members["_type"] == nil,
                      let written = occurrence.members["type"], member.provedPrimitiveValue(written) else {
                    return .unresolved
                }
                return DeviceProfileValidation.matchesLiteralNameType(written, code: type) ? .member : .nonmember
            case let .pattern(field, system, code):
                guard occurrence.representation == .object, occurrence.members["_" + field] == nil else {
                    return .unresolved
                }
                return RequiredBindingEvaluator.literalConceptSelection(occurrence.members[field], system: system, code: code)
            }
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

    struct PresentNodeCount {
        let parent: AdmissionOccurrencePath
        let count: Int
    }

    struct EmptyEvidence {
        var findings: [StructuralProfileEvidence.Finding] = []
        var notApplicable: [Int] = []
        var deviceInvariants: [InheritedInvariantFinding] = []
        var mappedCount = 0

        mutating func record(
            _ node: EmptyNode, parents: [AdmissionOccurrencePath], canonicalProfile: String, accounted: inout Set<Int>
        ) {
            for id in node.passed {
                guard let rule = GeneratedProfileValidation.emptyOccurrenceBoundRules[id], accounted.insert(id).inserted else {
                    continue
                }
                let identity = ProfileRuleIdentity.bound(id: id, canonicalRule: rule, canonicalProfile: canonicalProfile)
                for parent in parents {
                    findings.append(.init(
                        rule: identity, passed: true, occurrenceCount: 0, parentIndices: parent.indices, failedOccurrenceIndices: []
                    ))
                }
                mappedCount += 1
            }
            for id in node.absent where accounted.insert(id).inserted {
                notApplicable.append(id)
                mappedCount += 1
            }
        }

        mutating func recordPresent(
            _ ids: [Int], counts: [PresentNodeCount], canonicalProfile: String, accounted: inout Set<Int>
        ) {
            for id in ids {
                guard let rule = StructuralRuleEvaluator.presentNodeCanonicalRule(id), accounted.insert(id).inserted else {
                    continue
                }
                let identity = ProfileRuleIdentity.bound(id: id, canonicalRule: rule, canonicalProfile: canonicalProfile)
                for occurrence in counts {
                    findings.append(.init(
                        rule: identity,
                        passed: true,
                        occurrenceCount: occurrence.count,
                        parentIndices: occurrence.parent.indices,
                        failedOccurrenceIndices: []
                    ))
                }
                mappedCount += 1
            }
        }
    }

    private static func presentNodeCanonicalRule(_ id: Int) -> String? {
        GeneratedProfileValidation.emptyOccurrenceBoundRules[id]
            ?? GeneratedProfileValidation.presentCardinalityRules[id]
            ?? GeneratedProfileValidation.identifierRootBoundRules[id]?.canonicalRule
            ?? GeneratedProfileValidation.presentNodeAdditionalBoundRules[id]
    }

    static func presentNodePlan(_ encoded: String?, nodes: [EmptyNode]) -> [Int: [Int]] {
        guard let encoded, encoded.utf8.count <= 512 * 1024, let data = Data(base64Encoded: encoded) else {
            return [:]
        }
        var reader = EmptyPlanReader(bytes: Array(data))
        guard reader.read() == nodes.count, let count = reader.read(), count <= nodes.count else {
            return [:]
        }
        var result: [Int: [Int]] = [:]
        for _ in 0..<count {
            guard let index = reader.read(), nodes.indices.contains(index),
                  case .known(let extra) = reader.rules(), result[index] == nil,
                  !nodes[index].passed.isEmpty || !extra.isEmpty else {
                return [:]
            }
            let ids = nodes[index].passed + extra
            guard ids.count <= 2, ids.count != 2 || ids[0] != ids[1] else {
                return [:]
            }
            result[index] = extra
        }
        return reader.offset == data.count ? result : [:]
    }

    static func emptyPlan(_ encoded: String) -> EmptyRead<[EmptyNode]> {
        guard encoded.utf8.count <= 512 * 1024, let data = Data(base64Encoded: encoded) else {
            return .unresolved
        }
        var reader = EmptyPlanReader(bytes: Array(data))
        guard let count = reader.read(), count <= occurrenceBudget, count <= (data.count - reader.offset) / 4 else {
            return .unresolved
        }
        var nodes: [EmptyNode] = []
        nodes.reserveCapacity(count)
        for index in 0..<count {
            guard let parent = reader.read(), parent <= index,
                  let step = reader.read(), GeneratedProfileValidation.emptyOccurrenceSteps.indices.contains(step),
                  case .known(let passed) = reader.rules(), case .known(let absent) = reader.rules() else {
                return .unresolved
            }
            nodes.append(.init(parent: parent, step: step, passed: passed, absent: absent))
        }
        return reader.offset == data.count ? .known(nodes) : .unresolved
    }

    static func emptyOccurrenceEvidence(
        root: [String: LosslessJSONValue],
        encoded: String?,
        canonicalProfile: String,
        knownModifierContext: Bool,
        accounted: inout Set<Int>,
        presentPlan: String? = nil,
        devicePlan: [Int: DeviceLiteralPlan] = [:]
    ) -> EmptyEvidence {
        guard knownModifierContext, let encoded, case .known(let nodes) = emptyPlan(encoded) else {
            return .init()
        }
        var walker = EmptyWalker(root: root)
        var evidence = EmptyEvidence()
        let present = presentNodePlan(presentPlan, nodes: nodes)
        var pending: [(ids: [Int], counts: [PresentNodeCount])] = []
        var pendingDevice: [(DeviceLiteralPlan, [AdmissionOccurrencePath])] = []
        var deviceCache = DeviceLiteralCache()
        for (index, node) in nodes.enumerated() {
            guard walker.remaining > 0, !Task.isCancelled else {
                break
            }
            let step = GeneratedProfileValidation.emptyOccurrenceSteps[node.step]
            let ids = present[index].map { (node.passed + $0).filter { !accounted.contains($0) } } ?? []
            var counts: [PresentNodeCount] = []
            let device = devicePlan[index]
            var devicePaths: [AdmissionOccurrencePath] = []
            var allLiteral = true
            let state = walker.resolve(
                step,
                parent: node.parent,
                onPresent: ids.isEmpty ? nil : { parent, count in counts.append(.init(parent: parent, count: count)) },
                onOccurrence: device.map { plan in
                    { located in
                        allLiteral = allLiteral && deviceCache.proves(located, kind: plan.kind)
                        if allLiteral { devicePaths.append(located.indices) }
                    }
                }
            )
            walker.states.append(state)
            if case .empty(let parents) = state, walker.remaining > 0 {
                evidence.record(node, parents: parents, canonicalProfile: canonicalProfile, accounted: &accounted)
            } else if case .present = state, !counts.isEmpty, walker.remaining > 0 {
                pending.append((ids, counts))
            }
            if case .present = state, let device, allLiteral, !devicePaths.isEmpty, walker.remaining > 0 {
                pendingDevice.append((device, devicePaths))
            }
        }
        // An earlier empty witness retains priority, even when another route reached a populated node.
        if !Task.isCancelled {
            for (ids, counts) in pending {
                evidence.recordPresent(ids, counts: counts, canonicalProfile: canonicalProfile, accounted: &accounted)
            }
            for (plan, paths) in pendingDevice {
                evidence.recordDeviceLiteral(plan, paths: paths, canonicalProfile: canonicalProfile, accounted: &accounted)
            }
        }
        return evidence
    }
}
