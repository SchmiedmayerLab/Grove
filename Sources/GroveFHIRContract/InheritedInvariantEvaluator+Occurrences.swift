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

    /// Retain only the last successfully inspected compatible parent path within one source object.
    /// Each reuse still charges the exact original traversal cost to the occurrence budget.
    struct ParentCache {
        // Parent paths are nonempty; an empty path has no cached traversal.
        fileprivate var path: [Int] = []
        fileprivate var identifierSliceBindingField: Int?
        fileprivate var fixedCodingSlice: FixedCodingSlice?
        fileprivate var occurrences: [Located] = []
        fileprivate var cost = 0
    }

    static func collectFailures(
        _ root: [String: LosslessJSONValue],
        fields: [Int],
        opaque: [Int: [Int]],
        remaining: inout Int,
        into failures: inout [AdmissionFailure],
        identifierBounds: [Int: [Int]] = [:],
        skipping: Set<Int> = []
    ) {
        guard let resourceType = root["resourceType"]?.string else {
            return
        }
        var boundFailures: [AdmissionFailure] = []
        var parentCache = ParentCache()
        var identifierDiscriminators = IdentifierDiscriminators()
        for index in fields {
            guard !Task.isCancelled else {
                return
            }
            let field = GeneratedProfileValidation.inheritedInvariantFields[index]
            let located = locate(
                field, root: root, identifierDiscriminators: &identifierDiscriminators, remaining: &remaining, parentCache: &parentCache
            )
            if let rules = opaque[index] {
                OpaqueIdentifierInvariant.collectFailures(located, rules: rules, root: root, into: &failures)
            }
            guard case .known(let occurrences) = located,
                  case .known(let outcomes) = evaluateOccurrences(occurrences, checks: field.checks, remaining: &remaining, detailed: false) else {
                continue
            }
            if remaining > 0, outcomes.isEmpty, let ids = identifierBounds[index] {
                boundFailures += StructuralRuleEvaluator.identifierBounds(ids, count: occurrences.count, detailed: false)
                    .filter { !skipping.contains($0.rule.id) }
                    .map { .init(ruleID: $0.rule.id, location: resourceType + ".identifier", kind: .structural) }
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
        if !boundFailures.isEmpty, StructuralRuleEvaluator.modifierContextIsKnown(.object(root)) {
            failures += boundFailures
        }
    }

    static func evaluateOccurrences(
        _ occurrences: [Located], checks: [Rule], remaining: inout Int, detailed: Bool
    ) -> OutcomeRead {
        var literalStringWitness = false
        return evaluateOccurrences(
            occurrences,
            checks: checks,
            remaining: &remaining,
            detailed: detailed,
            literalStringWitness: &literalStringWitness
        )
    }

    static func evaluateOccurrences(
        _ occurrences: [Located], checks: [Rule], remaining: inout Int, detailed: Bool, literalStringWitness: inout Bool
    ) -> OutcomeRead {
        var outcomes: [FieldOutcome] = []
        literalStringWitness = literalStringWitness && !occurrences.isEmpty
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
                if detailed || !passed {
                    if literalStringWitness {
                        // The paired reader already proved the literal's lexical value.
                        literalStringWitness = passed && occurrence.representation == .primitive && occurrence.typeCode == "string"
                            && occurrence.hasValue && occurrence.members.isEmpty
                    }
                    outcomes.append(.init(rule: rule, indices: located.indices, passed: passed))
                }
            }
        }
        return .known(outcomes)
    }

    private static func countChildren(
        _ members: [String: LosslessJSONValue], shape: Int, remaining: inout Int
    ) -> ChildCounts? {
        let definition = GeneratedProfileValidation.inheritedInvariantShapes[shape]
        guard members.count <= 512 else {
            return nil
        }
        var result = ChildCounts()

        func inspect(_ index: Int) -> Bool {
            let child = GeneratedProfileValidation.inheritedInvariantMembers[index]
            guard case .known(let occurrences) = child.read(members, remaining: &remaining) else {
                return false
            }
            if child.logical != "id" { result.nonID += occurrences.count }
            if child.logical == "extension" { result.extensionCount = occurrences.count }
            if child.logical == "value" { result.valueCount = occurrences.count }
            return true
        }

        if let selection = definition.childSelection {
            guard var selected = selection.selected(members.keys) else {
                return nil
            }
            // Increasing bit positions retain the original reader order and budget effects.
            while selected != 0 {
                let position = selected.trailingZeroBitCount
                guard inspect(definition.children[position]) else {
                    return nil
                }
                selected &= selected - 1
            }
        } else {
            guard members.keys.allSatisfy(definition.knownNames.contains) else {
                return nil
            }
            for index in definition.children {
                guard inspect(index) else {
                    return nil
                }
            }
        }
        return result
    }

    static func locate(
        _ field: Field,
        root: [String: LosslessJSONValue],
        identifierDiscriminators: inout IdentifierDiscriminators,
        remaining: inout Int
    ) -> LocatedResult {
        var cache = ParentCache()
        return locate(field, root: root, identifierDiscriminators: &identifierDiscriminators, remaining: &remaining, parentCache: &cache)
    }

    static func locate(
        _ field: Field,
        root: [String: LosslessJSONValue],
        identifierDiscriminators: inout IdentifierDiscriminators,
        remaining: inout Int,
        parentCache: inout ParentCache
    ) -> LocatedResult {
        let root = Located(
            indices: .init(),
            occurrence: .init(index: 0, members: root, hasValue: false, representation: .object, shape: nil, typeCode: nil)
        )
        var located: [Located] = []
        if field.parents.isEmpty {
            guard appendStep(
                (field, 0),
                parent: root,
                identifierDiscriminators: &identifierDiscriminators,
                remaining: &remaining,
                into: &located
            ) else {
                return .unresolved
            }
        } else {
            guard case .known(let parents) = locateParents(
                field, root: root, identifierDiscriminators: &identifierDiscriminators, remaining: &remaining, cache: &parentCache
            ) else {
                return .unresolved
            }
            for parent in parents {
                guard appendStep(
                    (field, field.parents.count),
                    parent: parent,
                    identifierDiscriminators: &identifierDiscriminators,
                    remaining: &remaining,
                    into: &located
                ) else {
                    return .unresolved
                }
            }
        }
        if let sliceURL = field.sliceURL {
            return selectURLSlice(located, url: sliceURL)
        }
        return .known(located)
    }

    private static func locateParents(
        _ field: Field,
        root: Located,
        identifierDiscriminators: inout IdentifierDiscriminators,
        remaining: inout Int,
        cache: inout ParentCache
    ) -> LocatedResult {
        // Only selectors entirely within the parent walk can be reused here.
        let fixedCodingReusable = field.fixedCodingSlice.map {
            field.parents.indices.contains($0.position) && field.identifierSliceBindingField == nil
        } ?? true
        let reusable = !field.identifierExtensionSlice && field.componentPattern == nil && field.choiceType == nil && fixedCodingReusable
            && (field.identifierSliceBindingField == nil || (field.parents.count == 1 && field.sliceURL == nil))
        if reusable, cache.path == field.parents, cache.identifierSliceBindingField == field.identifierSliceBindingField,
           cache.fixedCodingSlice == field.fixedCodingSlice, cache.cost <= remaining {
            remaining -= cache.cost
            return .known(cache.occurrences)
        }
        let before = remaining
        var located: [Located] = []
        guard appendStep(
            (field, 0),
            parent: root,
            identifierDiscriminators: &identifierDiscriminators,
            remaining: &remaining,
            into: &located
        ) else {
            return .unresolved
        }
        for position in 1..<field.parents.count {
            if located.isEmpty { break }
            var next: [Located] = []
            for parent in located {
                guard appendStep(
                    (field, position),
                    parent: parent,
                    identifierDiscriminators: &identifierDiscriminators,
                    remaining: &remaining,
                    into: &next
                ) else {
                    return .unresolved
                }
            }
            located = next
        }
        if reusable {
            cache.path = field.parents
            cache.identifierSliceBindingField = field.identifierSliceBindingField
            cache.fixedCodingSlice = field.fixedCodingSlice
            cache.occurrences = located
            cache.cost = before - remaining
        }
        return .known(located)
    }

    // Apply the same selector at its original physical position for both parent and target reads.
    private static func appendStep(
        _ step: (field: Field, position: Int),
        parent: Located,
        identifierDiscriminators: inout IdentifierDiscriminators,
        remaining: inout Int,
        into located: inout [Located]
    ) -> Bool {
        let (field, position) = step
        let target = position == field.parents.count
        let index = target ? field.target : field.parents[position]
        let member = GeneratedProfileValidation.inheritedInvariantMembers[index]
        guard case .known(let occurrences) = member.read(parent.occurrence.members, remaining: &remaining, allowEmptyObject: target) else {
            return false
        }
        let selected: [Occurrence]
        if let selector = field.fixedCodingSlice, position == selector.position {
            guard case .known(let matching) = selectFixedCodingSlice(occurrences, selector: selector, remaining: &remaining) else {
                return false
            }
            selected = matching
        } else if position == 0 {
            guard case .known(let matching) = selectFirstMember(
                occurrences,
                field: field,
                memberIndex: index,
                identifierDiscriminators: &identifierDiscriminators,
                remaining: &remaining
            ) else {
                return false
            }
            selected = matching
        } else {
            selected = occurrences
        }
        for occurrence in selected {
            guard let path = parent.indices.appending(occurrence.index) else {
                return false
            }
            located.append(.init(indices: path, occurrence: occurrence))
        }
        return true
    }
}

extension InheritedInvariantEvaluator.Arm {
    /// Prove the compact, padded RFC 4648 subset. Whitespace and nonzero pad bits defer.
    static func canonicalBase64(_ text: String) -> Bool {
        let bytes = text.utf8
        guard !bytes.isEmpty, bytes.count.isMultiple(of: 4) else {
            return false
        }
        var previous: UInt8 = 0
        var padding = 0
        for (index, byte) in bytes.enumerated() {
            if index.isMultiple(of: 4096), Task.isCancelled {
                return false
            }
            if byte == 61 {
                padding += 1
                if padding > 2 {
                    return false
                }
            } else {
                guard padding == 0, byte.isASCIIAlphaNumeric || byte == 43 || byte == 47 else {
                    return false
                }
                previous = byte
            }
        }
        switch padding {
        case 1: return "AEIMQUYcgkosw048".utf8.contains(previous)
        case 2: return "AQgw".utf8.contains(previous)
        default: return true
        }
    }
}
