//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension InheritedInvariantEvaluator {
    struct ChildCounts {
        var nonID = 0
        var extensionCount = 0
        var valueCount = 0
    }

    struct FieldOutcome {
        let rule: Rule
        let indices: AdmissionOccurrencePath
        let passed: Bool
    }

    static func collectFailures(
        _ root: [String: LosslessJSONValue], fields: [Int], opaque: [Int: [Int]], remaining: inout Int, into failures: inout [AdmissionFailure]
    ) {
        guard let resourceType = root["resourceType"]?.string else {
            return
        }
        for index in fields {
            guard !Task.isCancelled else {
                return
            }
            let field = GeneratedProfileValidation.inheritedInvariantFields[index]
            let located = locate(field, root: root, remaining: &remaining)
            if let rules = opaque[index] {
                OpaqueIdentifierInvariant.collectFailures(located, rules: rules, root: root, into: &failures)
            }
            guard case .known(let occurrences) = located, !occurrences.isEmpty,
                  case .known(let outcomes) = evaluateOccurrences(occurrences, checks: field.checks, remaining: &remaining, detailed: false) else {
                continue
            }
            for outcome in outcomes {
                var path = resourceType
                for (position, memberIndex) in (field.parents + [field.target]).enumerated() {
                    let member = GeneratedProfileValidation.inheritedInvariantMembers[memberIndex]
                    path += "." + member.logical
                    if member.arms.contains(where: { $0.member.repeating }) { path += "[\(outcome.indices[position])]" }
                }
                failures.append(.init(ruleID: outcome.rule.id, location: path, kind: .inherited))
            }
        }
    }

    static func evaluateOccurrences(
        _ occurrences: [Located], checks: [Rule], remaining: inout Int, detailed: Bool
    ) -> OutcomeRead {
        var outcomes: [FieldOutcome] = []
        for located in occurrences {
            let occurrence = located.occurrence
            let counts: ChildCounts
            if occurrence.representation == .primitive {
                counts = ChildCounts(
                    nonID: occurrence.members["extension"] == nil ? 0 : 1,
                    extensionCount: 0,
                    valueCount: 0
                )
            } else {
                guard let shape = occurrence.shape,
                      let children = countChildren(occurrence.members, shape: shape, remaining: &remaining) else {
                    return .unresolved
                }
                counts = children
            }
            for rule in checks {
                let passed: Bool
                switch rule.predicate {
                case .element:
                    passed = occurrence.hasValue || counts.nonID > 0
                case .extensionXOR:
                    guard occurrence.representation == .object else {
                        return .unresolved
                    }
                    passed = (counts.extensionCount > 0) != (counts.valueCount > 0)
                }
                if detailed || !passed { outcomes.append(.init(rule: rule, indices: located.indices, passed: passed)) }
            }
        }
        return .known(outcomes)
    }

    private static func countChildren(
        _ members: [String: LosslessJSONValue], shape: Int, remaining: inout Int
    ) -> ChildCounts? {
        let definition = GeneratedProfileValidation.inheritedInvariantShapes[shape]
        guard members.count <= 512, members.keys.allSatisfy(definition.knownNames.contains) else {
            return nil
        }
        var result = ChildCounts()
        for index in definition.children {
            let child = GeneratedProfileValidation.inheritedInvariantMembers[index]
            guard case .known(let occurrences) = child.read(members, remaining: &remaining) else {
                return nil
            }
            if child.logical != "id" { result.nonID += occurrences.count }
            if child.logical == "extension" { result.extensionCount = occurrences.count }
            if child.logical == "value" { result.valueCount = occurrences.count }
        }
        return result
    }
}
