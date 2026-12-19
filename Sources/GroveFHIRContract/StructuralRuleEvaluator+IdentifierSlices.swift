//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension StructuralRuleEvaluator {
    /// A verified role pattern may match any Coding of the concept. Other complete literal
    /// Codings are compatible, but an occurrence matching two sibling slices is ambiguous.
    struct IdentifierSlicePartition {
        private enum Selection {
            case known([Int: [ParentOccurrence]])
            case unresolved
        }

        private enum RoleMatches {
            case known(Set<Int>)
            case unresolved
        }

        private let selected: Selection

        init(root: [String: LosslessJSONValue], bindingFields: [Int], remaining: inout Int) {
            selected = Self.select(root: root, bindingFields: bindingFields, remaining: &remaining)
        }

        private static func select(
            root: [String: LosslessJSONValue], bindingFields: [Int], remaining: inout Int
        ) -> Selection {
            let member = Member(name: "identifier", repeating: true, wireKind: .object)
            guard !bindingFields.isEmpty,
                  case .known(let values) = member.occurrences(in: root, remaining: &remaining) else {
                return .unresolved
            }

            var patterns: [(Int, RequiredBindingEvaluator.IdentifierSlice)] = []
            for index in bindingFields {
                guard let pattern = GeneratedProfileValidation.requiredBindingFields[index].identifierSlice else {
                    return .unresolved
                }
                patterns.append((index, pattern))
            }

            var partition: [Int: [ParentOccurrence]] = [:]
            for binding in bindingFields {
                guard partition.updateValue([], forKey: binding) == nil else {
                    return .unresolved
                }
            }
            for (index, value) in values.enumerated() {
                guard member.wireKind.matches(value), let object = value.object,
                      object["modifierExtension"] == nil, object["_modifierExtension"] == nil, object["_type"] == nil,
                      let concept = object["type"]?.object,
                      case .known(let matches) = matchingRoles(concept, patterns: patterns, remaining: &remaining), matches.count <= 1 else {
                    return .unresolved
                }
                if let binding = matches.first {
                    partition[binding, default: []].append(.init(members: object, indices: [index]))
                }
            }
            return .known(partition)
        }

        private static func matchingRoles(
            _ concept: [String: LosslessJSONValue],
            patterns: [(Int, RequiredBindingEvaluator.IdentifierSlice)],
            remaining: inout Int
        ) -> RoleMatches {
            guard let codings = concept["coding"]?.array, !codings.isEmpty else {
                return .unresolved
            }
            var matches = Set<Int>()
            for value in codings {
                guard let coding = value.object, let system = coding["system"]?.string,
                      InheritedInvariantEvaluator.literalAbsoluteURL(system), patterns.count <= remaining else {
                    return .unresolved
                }
                remaining -= patterns.count
                var single = concept
                single["coding"] = .array([value])
                for (index, pattern) in patterns {
                    switch RequiredBindingEvaluator.literalConceptSelection(.object(single), system: pattern.system, code: pattern.code) {
                    case .member: matches.insert(index)
                    case .nonmember: continue
                    case .unresolved: return .unresolved
                    }
                }
            }
            return .known(matches)
        }

        private static func evaluatePattern(
            _ identity: ProfileRuleIdentity,
            values: [LosslessJSONValue],
            pattern: RequiredBindingEvaluator.IdentifierSlice,
            parentIndices: [Int],
            remaining: inout Int
        ) -> StructuralProfileEvidence.Finding? {
            guard values.count == 1, let concept = values.first?.object,
                  case .known(let matches) = matchingRoles(concept, patterns: [(0, pattern)], remaining: &remaining) else {
                return nil
            }
            let passed = matches.contains(0)
            return .init(
                rule: identity,
                passed: passed,
                occurrenceCount: 1,
                parentIndices: parentIndices,
                failedOccurrenceIndices: passed ? [] : [0]
            )
        }

        func evaluate(
            _ field: Field, binding: Int, canonicalProfile: String, remaining: inout Int
        ) -> NestedResolution {
            guard case .known(let selected) = selected,
                  let parents = selected[binding],
                  let pattern = GeneratedProfileValidation.requiredBindingFields[binding].identifierSlice else {
                return .unresolved
            }
            if field.parents.isEmpty {
                // A slice bound applies to the complete selected collection, including zero matches.
                let values = parents.map { LosslessJSONValue.object($0.members) }
                let findings = field.checks.compactMap {
                    StructuralRuleEvaluator.evaluate(
                        $0.predicate,
                        identity: $0.identity(canonicalProfile: canonicalProfile),
                        occurrences: values,
                        literalShape: true,
                        selectedOccurrenceIndices: parents.compactMap { $0.indices.first }
                    )
                }
                return findings.count == field.checks.count ? .findings(findings) : .unresolved
            }
            guard !parents.isEmpty else {
                return .notApplicable
            }
            var findings: [StructuralProfileEvidence.Finding] = []
            for parent in parents {
                guard case .known(let values) = field.member.occurrences(in: parent.members, remaining: &remaining),
                      values.allSatisfy(field.wireKind.matches) else {
                    return .unresolved
                }
                for rule in field.checks {
                    let identity = rule.identity(canonicalProfile: canonicalProfile)
                    let outcome = rule.predicate == .identifierRolePattern
                        ? Self.evaluatePattern(identity, values: values, pattern: pattern, parentIndices: parent.indices, remaining: &remaining)
                        : StructuralRuleEvaluator.evaluate(
                            rule.predicate,
                            identity: identity,
                            occurrences: values,
                            literalShape: true,
                            parentIndices: parent.indices
                        )
                    guard let finding = outcome else {
                        return .unresolved
                    }
                    findings.append(finding)
                }
            }
            return .findings(findings)
        }
    }
}
