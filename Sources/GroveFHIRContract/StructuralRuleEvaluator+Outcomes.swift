//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension StructuralRuleEvaluator {
    struct FieldOutcome {
        let rule: Rule
        let passed: Bool
        let occurrenceCount: Int
        let parents: AdmissionOccurrencePath
        let failures: [Int]
        var selectedOccurrenceIndices: [Int] = []

        func evidence(canonicalProfile: String) -> StructuralProfileEvidence.Finding {
            .init(
                rule: rule.identity(canonicalProfile: canonicalProfile),
                passed: passed,
                occurrenceCount: occurrenceCount,
                parentIndices: parents.indices,
                failedOccurrenceIndices: failures,
                selectedOccurrenceIndices: selectedOccurrenceIndices
            )
        }
    }

    struct DirectResult {
        var findings: [FieldOutcome] = []
        var unresolved: [Int] = []
        var presentCount: Int?
    }

    struct IdentifierSliceGroup: Sendable {
        let bindings: [Int]
        var fields: [Int]
    }

    struct NestedSelection: Sendable {
        let ordinary: [Int]
        let identifierGroups: [IdentifierSliceGroup]
    }

    struct NestedEvidence {
        var findings: [StructuralProfileEvidence.Finding] = []
        var unresolved: [Int] = []
        var notApplicable: [Int] = []
    }

    static func evaluateBound(_ rule: Rule, count: Int, literalShape: Bool, parents: AdmissionOccurrencePath = .init()) -> FieldOutcome? {
        guard literalShape else {
            return nil
        }
        let passed: Bool
        switch rule.predicate {
        case .minimum(let bound): passed = count >= bound
        case .maximum(let bound): passed = count <= bound
        case .unboundedMaximum: passed = true
        default: return nil
        }
        return .init(rule: rule, passed: passed, occurrenceCount: count, parents: parents, failures: [])
    }

    static func evaluate(
        _ rule: Rule, occurrences: [LosslessJSONValue], literalShape: Bool, parents: AdmissionOccurrencePath = .init()
    ) -> FieldOutcome? {
        let count = occurrences.count
        let failures: [Int]
        switch rule.predicate {
        case .minimum, .maximum, .unboundedMaximum:
            return evaluateBound(rule, count: count, literalShape: literalShape, parents: parents)
        case .booleanType:
            guard count > 0 else {
                return nil
            }
            failures = occurrences.indices.filter { !WireKind.boolean.matches(occurrences[$0]) }
        case .identifierRolePattern, .primitiveType:
            return nil  // Executed only under their exact nested selection.
        case .literalCode(let expected):
            guard count > 0, literalShape, occurrences.allSatisfy(Self.plainCode) else {
                return nil
            }
            failures = occurrences.indices.filter { occurrences[$0].string?.utf8.elementsEqual(expected.utf8) != true }
        }
        return .init(rule: rule, passed: failures.isEmpty, occurrenceCount: count, parents: parents, failures: failures)
    }

    static func evaluateDirect(
        _ field: Field,
        root: [String: LosslessJSONValue],
        remaining: inout Int,
        detailed: Bool,
        skipping: Set<Int> = []
    ) -> DirectResult {
        var result = DirectResult()
        guard case .known(let occurrences) = field.member.occurrences(in: root, remaining: &remaining) else {
            if detailed { result.unresolved = field.checks.map(\.id) }
            return result
        }
        let literalShape = occurrences.allSatisfy(field.wireKind.matches)
        if detailed, literalShape, !occurrences.isEmpty, remaining > 0 {
            result.presentCount = occurrences.count
        }
        for rule in field.checks where !skipping.contains(rule.id) {
            if let outcome = evaluate(rule, occurrences: occurrences, literalShape: literalShape) {
                if detailed || !outcome.passed { result.findings.append(outcome) }
            } else if detailed {
                result.unresolved.append(rule.id)
            }
        }
        return result
    }

    static func collectNestedEvidence(
        _ nested: NestedProfile, root: [String: LosslessJSONValue], remaining: inout Int, canonicalProfile: String
    ) -> NestedEvidence {
        var result = NestedEvidence()
        var identifierPartition: IdentifierSlicePartition?
        for index in nested.fields {
            let field = GeneratedProfileValidation.nestedStructuralFields[index]
            let outcome: NestedResolution
            if let binding = field.identifierSliceBindingField {
                if identifierPartition == nil {
                    identifierPartition = IdentifierSlicePartition(root: root, bindingFields: nested.identifierSliceBindings, remaining: &remaining)
                }
                outcome = identifierPartition?.evaluate(field, binding: binding, detailed: true, remaining: &remaining) ?? .unresolved
            } else {
                outcome = evaluateNested(field, root: root, remaining: &remaining, detailed: true)
            }
            switch outcome {
            case .findings(let results): result.findings += results.map { $0.evidence(canonicalProfile: canonicalProfile) }
            case .notApplicable: result.notApplicable += field.checks.map(\.id)
            case .unresolved: result.unresolved += field.checks.map(\.id)
            }
        }
        return result
    }

    static func nestedSelection(_ profiles: [NestedProfile]) -> NestedSelection {
        var ordinary: [Int] = []
        var seen: Set<Int> = []
        var groups: [IdentifierSliceGroup] = []
        for profile in profiles {
            let slices = profile.fields.filter { GeneratedProfileValidation.nestedStructuralFields[$0].identifierSliceBindingField != nil }
            for field in profile.fields where GeneratedProfileValidation.nestedStructuralFields[field].identifierSliceBindingField == nil {
                if seen.insert(field).inserted { ordinary.append(field) }
            }
            if !slices.isEmpty {
                if let index = groups.firstIndex(where: { $0.bindings == profile.identifierSliceBindings }) {
                    var previous = Set(groups[index].fields)
                    groups[index].fields += slices.filter { previous.insert($0).inserted }
                } else {
                    groups.append(.init(bindings: profile.identifierSliceBindings, fields: slices))
                }
            }
        }
        return .init(ordinary: ordinary, identifierGroups: groups)
    }

    static func collectFailures(
        _ root: [String: LosslessJSONValue],
        fields: (direct: [Int], nested: NestedSelection),
        skipping: Set<Int>,
        remaining: inout Int,
        into failures: inout [AdmissionFailure]
    ) {
        guard let resourceType = root["resourceType"]?.string else {
            return
        }
        for index in fields.direct {
            guard !Task.isCancelled else {
                return
            }
            let field = GeneratedProfileValidation.structuralFields[index]
            for failure in evaluateDirect(field, root: root, remaining: &remaining, detailed: false, skipping: skipping).findings {
                appendFailure(failure, field: field, resourceType: resourceType, into: &failures)
            }
        }
        for index in fields.nested.ordinary {
            guard !Task.isCancelled else {
                return
            }
            let field = GeneratedProfileValidation.nestedStructuralFields[index]
            if case .findings(let outcomes) = evaluateNested(field, root: root, remaining: &remaining, detailed: false) {
                for failure in outcomes { appendFailure(failure, field: field, resourceType: resourceType, into: &failures) }
            }
        }
        collectSliceFailures(root, groups: fields.nested.identifierGroups, resourceType: resourceType, remaining: &remaining, into: &failures)
    }

    private static func collectSliceFailures(
        _ root: [String: LosslessJSONValue],
        groups: [IdentifierSliceGroup],
        resourceType: String,
        remaining: inout Int,
        into failures: inout [AdmissionFailure]
    ) {
        for group in groups {
            guard !Task.isCancelled else {
                return
            }
            let partition = IdentifierSlicePartition(root: root, bindingFields: group.bindings, remaining: &remaining)
            for index in group.fields {
                let field = GeneratedProfileValidation.nestedStructuralFields[index]
                guard let binding = field.identifierSliceBindingField else {
                    continue
                }
                if case .findings(let outcomes) = partition.evaluate(field, binding: binding, detailed: false, remaining: &remaining) {
                    for failure in outcomes { appendFailure(failure, field: field, resourceType: resourceType, into: &failures) }
                }
            }
        }
    }

    private static func appendFailure(_ failure: FieldOutcome, field: Field, resourceType: String, into failures: inout [AdmissionFailure]) {
        var location = resourceType
        for (position, parent) in field.parents.enumerated() {
            location += "." + parent.name
            if parent.repeating { location += "[\(failure.parents[position])]" }
        }
        location += "." + field.name
        if field.member.repeating, !failure.failures.isEmpty {
            for index in failure.failures {
                failures.append(.init(ruleID: failure.rule.id, location: location + "[\(index)]", kind: .structural))
            }
        } else {
            failures.append(.init(ruleID: failure.rule.id, location: location, kind: .structural))
        }
    }

    private static func plainCode(_ occurrence: LosslessJSONValue) -> Bool {
        guard let value = occurrence.string, !value.isEmpty, value.utf8.prefix(257).count <= 256 else {
            return false
        }
        return value.utf8.allSatisfy { byte in
            (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 46 || byte == 95 || byte == 45
        }
    }
}

extension StructuralRuleEvaluator {
    struct OrdinaryAbsence: Sendable {
        let fieldIndex: Int
        let parentBounds: [GeneratedProfileValidation.Cardinality]
        let ruleIDs: [Int]
    }

    struct PresentCardinality: Sendable {
        let direct: [Int: [Int]]
        let inherited: [Int: [Int]]
    }

    private static func resolveParents(
        _ path: [Member],
        root: [String: LosslessJSONValue],
        remaining: inout Int,
        requireKnownModifierContext: Bool = false,
        bounds: [GeneratedProfileValidation.Cardinality] = []
    ) -> ParentResolution {
        var current = [ParentOccurrence(members: root, indices: .init())]
        for (position, step) in path.enumerated() {
            var next: [ParentOccurrence] = []
            for parent in current {
                guard case .known(let occurrences) = step.occurrences(in: parent.members, remaining: &remaining) else {
                    return .unresolved
                }
                if let bound = bounds.isEmpty ? nil : bounds[position],
                   occurrences.count < bound.minimum || bound.maximum.map({ occurrences.count > $0 }) == true {
                    return .unresolved
                }
                for (index, occurrence) in occurrences.enumerated() {
                    guard step.wireKind.matches(occurrence), let object = occurrence.object,
                          object["modifierExtension"] == nil,
                          !requireKnownModifierContext || !hasUnprovedModifierContext(object),
                          let indices = parent.indices.appending(index) else {
                        return .unresolved
                    }
                    next.append(ParentOccurrence(members: object, indices: indices))
                }
            }
            current = next
            if current.isEmpty {
                break
            }
        }
        return .known(current)
    }

    /// Evaluate residual aggregate bounds using the count from the existing inherited Identifier reader.
    static func identifierBounds(_ ids: [Int], count: Int, detailed: Bool) -> [FieldOutcome] {
        ids.compactMap { id in
            guard let rule = GeneratedProfileValidation.identifierRootBoundRules[id],
                  let result = evaluateBound(rule, count: count, literalShape: true), detailed || !result.passed else {
                return nil
            }
            return result
        }
    }

    /// Only generated min=0 or max=* rules use this complete, present occurrence count.
    static func presentCardinalityFindings(
        _ ids: [Int], count: Int, canonicalProfile: String
    ) -> [StructuralProfileEvidence.Finding] {
        guard count > 0 else {
            return []
        }
        return ids.compactMap { id in
            guard let rule = GeneratedProfileValidation.presentCardinalityRules[id] else {
                return nil
            }
            return .init(
                rule: .bound(id: id, canonicalRule: rule, canonicalProfile: canonicalProfile),
                passed: true,
                occurrenceCount: count,
                parentIndices: [],
                failedOccurrenceIndices: []
            )
        }
    }

    static func ordinaryParentAbsence(
        root: [String: LosslessJSONValue], profileIdentity: [String], nested: NestedProfile, knownModifierContext: Bool
    ) -> Set<Int> {
        guard GeneratedProfileValidation.ordinaryParentAbsenceCoverageSHA256 == GeneratedProfileValidation.coverageSHA256,
              profileIdentity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let applications = GeneratedProfileValidation.ordinaryParentAbsenceProfiles[profileIdentity],
              knownModifierContext else {
            return []
        }
        let fields = Set(nested.fields)
        var remaining = occurrenceBudget
        var absent: Set<Int> = []
        for application in applications {
            guard remaining > 0 else {
                break
            }
            guard fields.contains(application.fieldIndex) else {
                continue
            }
            let field = GeneratedProfileValidation.nestedStructuralFields[application.fieldIndex]
            guard field.identifierSliceBindingField == nil, !field.parents.isEmpty,
                  application.parentBounds.count == field.parents.count,
                  application.parentBounds.last?.minimum == 0,
                  case .known(let parents) = resolveParents(
                      field.parents,
                      root: root,
                      remaining: &remaining,
                      requireKnownModifierContext: true,
                      bounds: application.parentBounds
                  ), parents.isEmpty, remaining > 0 else {
                continue
            }
            absent.formUnion(application.ruleIDs)
        }
        return absent
    }

    static func evaluateNested(
        _ field: Field, root: [String: LosslessJSONValue], remaining: inout Int, detailed: Bool
    ) -> NestedResolution {
        if field.checks.count == 1, let rule = field.checks.first, case .primitiveType = rule.predicate {
            guard !hasUnprovedModifierContext(root), case .known(let parents) = resolveParents(
                field.parents, root: root, remaining: &remaining, requireKnownModifierContext: true
            ) else {
                return .unresolved
            }
            return evaluateNestedPrimitiveType(field, rule: rule, parents: parents, remaining: &remaining, detailed: detailed)
        }
        guard case .known(let parents) = resolveParents(field.parents, root: root, remaining: &remaining) else {
            return .unresolved
        }
        guard !parents.isEmpty else {
            return .notApplicable
        }
        var groups: [(AdmissionOccurrencePath, [LosslessJSONValue])] = []
        for parent in parents {
            guard case .known(let occurrences) = field.member.occurrences(in: parent.members, remaining: &remaining),
                  occurrences.allSatisfy(field.wireKind.matches) else {
                return .unresolved
            }
            groups.append((parent.indices, occurrences))
        }
        var findings: [FieldOutcome] = []
        for rule in field.checks {
            for (indices, occurrences) in groups {
                guard let outcome = evaluate(
                    rule,
                    occurrences: occurrences,
                    literalShape: true,
                    parents: indices
                ) else {
                    return .unresolved
                }
                if detailed || !outcome.passed { findings.append(outcome) }
            }
        }
        return .findings(findings)
    }

    /// An ordinary nested primitive uses the same bounded lexical and companion reader as inherited predicates.
    /// Lexical representations outside that reader's proved subset remain unresolved.
    private static func evaluateNestedPrimitiveType(
        _ field: Field, rule: Rule, parents: [ParentOccurrence], remaining: inout Int, detailed: Bool
    ) -> NestedResolution {
        guard case .primitiveType(let code) = rule.predicate else {
            return .unresolved
        }
        let arm = InheritedInvariantEvaluator.Arm(
            name: field.name,
            repeating: field.member.repeating,
            wireKind: field.wireKind,
            representation: .primitive,
            typeCode: code,
            shape: nil
        )
        var findings: [FieldOutcome] = []
        var applicable = false
        for parent in parents {
            guard let (count, failed) = readNestedPrimitive(field, arm: arm, parent: parent, remaining: &remaining) else {
                return .unresolved
            }
            guard count > 0 else {
                continue
            }
            applicable = true
            if detailed || !failed.isEmpty {
                findings.append(.init(
                    rule: rule, passed: failed.isEmpty, occurrenceCount: count, parents: parent.indices, failures: failed
                ))
            }
        }
        return applicable ? .findings(findings) : .notApplicable
    }

    private static func readNestedPrimitive(
        _ field: Field, arm: InheritedInvariantEvaluator.Arm, parent: ParentOccurrence, remaining: inout Int
    ) -> (count: Int, failed: [Int])? {
        let count: Int
        var failed: [Int] = []
        if parent.members[field.member.metadataName] != nil {
            guard case .known(let occurrences) = arm.read(parent.members, remaining: &remaining, allowEmptyObject: false) else {
                return nil
            }
            do {
                for occurrence in occurrences {
                    try StaticObservationPresenceProjection.proveOccurrence(
                        occurrence, remaining: &remaining, requireLiteralPrimitiveExtensionPayload: true
                    )
                }
            } catch {
                return nil
            }
            count = occurrences.count
        } else {
            guard case .known(let occurrences) = field.member.occurrences(in: parent.members, remaining: &remaining) else {
                return nil
            }
            count = occurrences.count
            for (index, occurrence) in occurrences.enumerated() {
                if !field.wireKind.matches(occurrence) {
                    failed.append(index)
                } else if !arm.provedPrimitiveValue(occurrence) {
                    return nil
                }
            }
        }
        return (count, failed)
    }
}
