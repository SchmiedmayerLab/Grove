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
                    guard let path = AdmissionOccurrencePath().appending(index) else {
                        return .unresolved
                    }
                    partition[binding, default: []].append(.init(members: object, indices: path))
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
                // An empty pattern list does not require a literal discriminator.
                guard !patterns.isEmpty else {
                    continue
                }
                var single = concept
                single["coding"] = .array([value])
                guard let discriminator = RequiredBindingEvaluator.literalConceptDiscriminator(.object(single)) else {
                    return .unresolved
                }
                for (index, pattern) in patterns where discriminator.membership(system: pattern.system, code: pattern.code) == .member {
                    matches.insert(index)
                }
            }
            return .known(matches)
        }

        private static func evaluatePattern(
            _ rule: Rule,
            values: [LosslessJSONValue],
            pattern: RequiredBindingEvaluator.IdentifierSlice,
            parents: AdmissionOccurrencePath,
            remaining: inout Int
        ) -> FieldOutcome? {
            guard values.count == 1, let concept = values.first?.object,
                  case .known(let matches) = matchingRoles(concept, patterns: [(0, pattern)], remaining: &remaining) else {
                return nil
            }
            let passed = matches.contains(0)
            return .init(rule: rule, passed: passed, occurrenceCount: 1, parents: parents, failures: passed ? [] : [0])
        }

        private static func evaluateBounds(_ field: Field, parents: [ParentOccurrence], detailed: Bool) -> NestedResolution {
            // A bound applies to the complete selected collection, including zero matches.
            var findings: [FieldOutcome] = []
            for rule in field.checks {
                guard var outcome = StructuralRuleEvaluator.evaluateBound(rule, count: parents.count, literalShape: true) else {
                    return .unresolved
                }
                if detailed { outcome.selectedOccurrenceIndices = parents.map { $0.indices[0] } }
                if detailed || !outcome.passed { findings.append(outcome) }
            }
            return .findings(findings)
        }

        func evaluate(
            _ field: Field, binding: Int, detailed: Bool, remaining: inout Int
        ) -> NestedResolution {
            guard case .known(let selected) = selected,
                  let parents = selected[binding],
                  let pattern = GeneratedProfileValidation.requiredBindingFields[binding].identifierSlice else {
                return .unresolved
            }
            if field.parents.isEmpty {
                return Self.evaluateBounds(field, parents: parents, detailed: detailed)
            }
            var findings: [FieldOutcome] = []
            guard !parents.isEmpty else {
                return .notApplicable
            }
            for parent in parents {
                guard case .known(let values) = field.member.occurrences(in: parent.members, remaining: &remaining),
                      values.allSatisfy(field.wireKind.matches) else {
                    return .unresolved
                }
                for rule in field.checks {
                    let outcome = rule.predicate == .identifierRolePattern
                        ? Self.evaluatePattern(rule, values: values, pattern: pattern, parents: parent.indices, remaining: &remaining)
                        : StructuralRuleEvaluator.evaluate(rule, occurrences: values, literalShape: true, parents: parent.indices)
                    guard let outcome else {
                        return .unresolved
                    }
                    if detailed || !outcome.passed { findings.append(outcome) }
                }
            }
            return .findings(findings)
        }
    }
}
