//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// One independently proved inherited invariant outcome at an exact physical source occurrence.
package struct InheritedInvariantFinding: Equatable, Sendable {
    package let rule: ProfileRuleIdentity
    package let occurrenceIndices: [Int]
    package let passed: Bool
}

/// Specialized execution of the exact common Element and Extension invariants.
enum InheritedInvariantEvaluator {
    enum Predicate: Equatable, Sendable {
        case element, extensionXOR
    }

    enum Representation: Equatable, Sendable {
        case primitive, scalar, object
    }

    struct Rule: Sendable {
        let id: Int
        let canonicalRule: String
        let predicate: Predicate
    }

    struct Arm: Sendable {
        let member: StructuralRuleEvaluator.Member
        let representation: Representation
        let typeCode: String
        let shape: Int?

        init(
            name: String,
            repeating: Bool,
            wireKind: StructuralRuleEvaluator.WireKind,
            representation: Representation,
            typeCode: String,
            shape: Int?
        ) {
            member = .init(name: name, repeating: repeating, wireKind: wireKind)
            self.representation = representation
            self.typeCode = typeCode
            self.shape = shape
        }

        func read(
            _ members: [String: LosslessJSONValue], remaining: inout Int, allowEmptyObject: Bool
        ) -> ReadResult {
            if representation == .primitive {
                return readPrimitivePair(members, remaining: &remaining)
            }
            guard case .known(let values) = member.occurrences(
                in: members, remaining: &remaining, allowEmptyObjects: allowEmptyObject && representation == .object
            ) else {
                return .unresolved
            }
            var result: [Occurrence] = []
            for (index, value) in values.enumerated() {
                if representation == .object {
                    guard let object = value.object, object["resourceType"] == nil, object["modifierExtension"] == nil else {
                        return .unresolved
                    }
                    result.append(.init(
                        index: index, members: object, hasValue: false, representation: representation, shape: shape, typeCode: typeCode
                    ))
                } else {
                    guard member.wireKind.matches(value) else {
                        return .unresolved
                    }
                    result.append(.init(index: index, members: [:], hasValue: true, representation: representation, shape: nil, typeCode: typeCode))
                }
            }
            return .known(result)
        }
    }

    struct Member: Sendable {
        let logical: String
        let choice: Bool
        let knownNames: Set<String>
        let arms: [Arm]
        let ordinary: Bool
        private let metadataPrefix: String

        init(logical: String, choice: Bool, knownNames: [String], arms: [Arm]) {
            self.logical = logical
            self.choice = choice
            let names = Set(knownNames)
            self.knownNames = names
            self.arms = arms
            metadataPrefix = choice ? "_" + logical : ""
            if !choice, arms.count == 1, let arm = arms.first,
               names == [arm.member.name, arm.member.metadataName] {
                ordinary = true
            } else {
                ordinary = false
            }
        }

        func read(
            _ members: [String: LosslessJSONValue], remaining: inout Int, allowEmptyObject: Bool = false
        ) -> ReadResult {
            if ordinary {
                return arms[0].read(members, remaining: &remaining, allowEmptyObject: allowEmptyObject)
            }
            if choice {
                guard members.count <= 512 else {
                    return .unresolved
                }
                if members.keys.contains(where: { ($0.hasPrefix(logical) || $0.hasPrefix(metadataPrefix)) && !knownNames.contains($0) }) {
                    return .unresolved
                }
            }
            guard knownNames.contains(where: { members[$0] != nil }) else {
                return .known([])
            }
            var matching: Arm?
            for arm in arms where members[arm.member.name] != nil || members[arm.member.metadataName] != nil {
                guard matching == nil else {
                    return .unresolved
                }
                matching = arm
            }
            guard let arm = matching, !knownNames.contains(where: {
                members[$0] != nil && $0 != arm.member.name && $0 != arm.member.metadataName
            }) else {
                return .unresolved
            }
            return arm.read(members, remaining: &remaining, allowEmptyObject: allowEmptyObject)
        }
    }

    struct Shape: Sendable {
        struct ChildSelection: Sendable {
            let byMember: [String: UInt64]
            let always: UInt64

            func selected(_ members: Dictionary<String, LosslessJSONValue>.Keys) -> UInt64? {
                var result = always
                for name in members {
                    guard let positions = byMember[name] else {
                        return nil
                    }
                    result |= positions
                }
                return result
            }
        }

        let children: [Int]
        let knownNames: Set<String>
        let childSelection: ChildSelection?

        init(children: [Int], knownNames: [String]) {
            self.children = children
            let names = Set(knownNames)
            self.knownNames = names
            guard children.count <= UInt64.bitWidth else {
                childSelection = nil
                return
            }
            var byMember = Dictionary(uniqueKeysWithValues: names.map { ($0, UInt64(0)) })
            var always: UInt64 = 0
            for (position, index) in children.enumerated() {
                let child = GeneratedProfileValidation.inheritedInvariantMembers[index]
                let bit = UInt64(1) << position
                if child.ordinary, child.knownNames.allSatisfy(names.contains) {
                    for name in child.knownNames { byMember[name, default: 0] |= bit }
                } else {
                    // Choice and special readers can refuse even when their own recognized fields are absent.
                    always |= bit
                }
            }
            childSelection = .init(byMember: byMember, always: always)
        }
    }

    struct Field: Sendable {
        let parents: [Int]
        let target: Int
        let sliceURL: String?
        let identifierSliceBindingField: Int?
        let identifierExtensionSlice: Bool
        let choiceType: String?
        let componentPattern: ComponentPattern?
        let fixedCodingSlice: FixedCodingSlice?
        let checks: [Rule]

        init(
            parents: [Int],
            target: Int,
            sliceURL: String? = nil,
            identifierSliceBindingField: Int? = nil,
            identifierExtensionSlice: Bool = false,
            choiceType: String? = nil,
            componentPattern: ComponentPattern? = nil,
            fixedCodingSlice: FixedCodingSlice? = nil,
            checks: [Rule]
        ) {
            self.parents = parents
            self.target = target
            self.sliceURL = sliceURL
            self.identifierSliceBindingField = identifierSliceBindingField
            self.identifierExtensionSlice = identifierExtensionSlice
            self.choiceType = choiceType
            self.componentPattern = componentPattern
            self.fixedCodingSlice = fixedCodingSlice
            self.checks = checks
        }
    }

    struct Profile: Sendable {
        let fields: [Int]
        let effectiveRuleCount: Int
        let unmappedRuleCount: Int
    }

    struct Occurrence {
        let index: Int
        let members: [String: LosslessJSONValue]
        let hasValue: Bool
        let representation: Representation
        let shape: Int?
        let typeCode: String?
    }

    enum ReadResult {
        case known([Occurrence])
        case unresolved
    }

    struct Located {
        let indices: AdmissionOccurrencePath
        let occurrence: Occurrence
    }

    enum LocatedResult {
        case known([Located])
        case unresolved
    }

    enum OutcomeRead {
        case known([FieldOutcome])
        case unresolved
    }
}

extension InheritedInvariantEvaluator {
    static func evaluate(
        _ root: [String: LosslessJSONValue],
        profile: Profile,
        canonicalIdentity: String,
        remaining: inout Int,
        presentCardinality: [Int: [Int]] = [:],
        identifierBounds: [Int: [Int]] = [:],
        identifierValueTypes: [Int: Int] = [:],
        identifierSystemType: IdentifierSystemType? = nil
    ) -> Evaluation {
        var result = Evaluation()
        var identifierDiscriminators = IdentifierDiscriminators()
        let identifiers = OpaqueIdentifierInvariant.fields(for: canonicalIdentity)
        for index in profile.fields {
            let field = GeneratedProfileValidation.inheritedInvariantFields[index]
            let located = locate(field, root: root, identifierDiscriminators: &identifierDiscriminators, remaining: &remaining)
            if let rules = identifiers[index] {
                result.checkIdentifiers(located, rules: rules, profile: canonicalIdentity, root: root)
            }
            guard case .known(let occurrences) = located else {
                result.unresolved += field.checks.map(\.id)
                continue
            }
            let valueType = identifierValueTypes[index]
            var literalStringWitness = valueType != nil
            guard case .known(let outcomes) = evaluateOccurrences(
                occurrences, checks: field.checks, remaining: &remaining, detailed: true, literalStringWitness: &literalStringWitness
            ) else {
                result.unresolved += field.checks.map(\.id)
                continue
            }
            if remaining > 0, let ids = identifierBounds[index], outcomes.allSatisfy(\.passed) {
                let bounds = StructuralRuleEvaluator.identifierBounds(ids, count: occurrences.count, detailed: true)
                result.conditionalCardinalityFindings += bounds.map { $0.evidence(canonicalProfile: canonicalIdentity) }
            }
            guard !occurrences.isEmpty else {
                result.notApplicable += field.checks.map(\.id)
                continue
            }
            if remaining > 0, let ids = presentCardinality[index], outcomes.allSatisfy(\.passed) {
                result.conditionalCardinalityFindings += StructuralRuleEvaluator.presentCardinalityFindings(
                    ids, count: occurrences.count, canonicalProfile: canonicalIdentity
                )
            }
            if literalStringWitness, remaining > 0, !Task.isCancelled, let id = valueType,
               let canonicalRule = GeneratedProfileValidation.identifierValueTypeRules[id] {
                let identity = ProfileRuleIdentity.bound(id: id, canonicalRule: canonicalRule, canonicalProfile: canonicalIdentity)
                result.presentTypeFindings.append(.init(
                    rule: identity, passed: true, occurrenceCount: occurrences.count, parentIndices: [], failedOccurrenceIndices: []
                ))
            }
            if remaining > 0, !Task.isCancelled, let identifierSystemType, identifierSystemType.field == index,
               outcomes.allSatisfy(\.passed), let finding = identifierSystemType.finding(occurrences, root: root) {
                result.presentTypeFindings.append(finding)
            }
            result.recordFindings(outcomes, for: field, canonicalIdentity: canonicalIdentity)
        }
        return result
    }
}

extension InheritedInvariantEvaluator {
    struct IdentifierSystemType: Sendable {
        let field: Int
        let rule: ProfileRuleIdentity

        func finding(_ occurrences: [Located], root: [String: LosslessJSONValue]) -> StructuralProfileEvidence.Finding? {
            guard !occurrences.isEmpty, let identifiers = root["identifier"]?.array else {
                return nil
            }
            var supplied = occurrences.makeIterator()
            var positions: [Int] = []
            for (position, original) in identifiers.enumerated() {
                guard let identifier = original.object, identifier["use"] == nil, identifier["_use"] == nil else {
                    return nil
                }
                if identifier["system"] == nil && identifier["_system"] == nil {
                    continue
                }
                guard let located = supplied.next(), located.indices.count == 2,
                      located.indices[0] == position, located.indices[1] == 0,
                      identifier["_system"] == nil, let literal = identifier["system"]?.string,
                      InheritedInvariantEvaluator.literalAbsoluteURL(literal) else {
                    return nil
                }
                positions.append(position)
            }
            guard supplied.next() == nil else {
                return nil
            }
            return .init(
                rule: rule,
                passed: true,
                occurrenceCount: positions.count,
                parentIndices: [],
                failedOccurrenceIndices: [],
                selectedOccurrenceIndices: positions
            )
        }
    }

    struct Evaluation {
        var mappedIdentifiers = 0
        var findings: [InheritedInvariantFinding] = []
        var conditionalCardinalityFindings: [StructuralProfileEvidence.Finding] = []
        var presentTypeFindings: [StructuralProfileEvidence.Finding] = []
        var unresolved: [Int] = []
        var notApplicable: [Int] = []

        fileprivate mutating func recordFindings(
            _ outcomes: [FieldOutcome], for field: InheritedInvariantEvaluator.Field, canonicalIdentity: String
        ) {
            // Preserve the detailed API's rule-major, occurrence-minor order.
            for rule in field.checks {
                let identity = ProfileRuleIdentity.bound(id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: canonicalIdentity)
                for outcome in outcomes where outcome.rule.id == rule.id {
                    findings.append(.init(rule: identity, occurrenceIndices: outcome.indices.indices, passed: outcome.passed))
                }
            }
        }
    }
}

extension InheritedInvariantEvaluator.Arm {
    private enum ArraySide {
        case known([LosslessJSONValue])
        case unresolved
    }

    private func readPrimitivePair(
        _ members: [String: LosslessJSONValue], remaining: inout Int
    ) -> InheritedInvariantEvaluator.ReadResult {
        let raw = members[member.name]
        let metadata = members[member.metadataName]
        if raw == nil && metadata == nil {
            return .known([])
        }
        if member.repeating {
            guard case .known(let values) = arraySide(raw), case .known(let annotations) = arraySide(metadata),
                  values.isEmpty || annotations.isEmpty || values.count == annotations.count else {
                return .unresolved
            }
            let count = max(values.count, annotations.count)
            guard count <= remaining else {
                return .unresolved
            }
            remaining -= count
            var result: [InheritedInvariantEvaluator.Occurrence] = []
            for index in 0..<count {
                let value = values.isEmpty ? nil : withoutNull(values[index])
                let annotation = annotations.isEmpty ? nil : withoutNull(annotations[index])
                guard let occurrence = primitive(value: value, annotation: annotation, index: index, remaining: &remaining) else {
                    return .unresolved
                }
                result.append(occurrence)
            }
            return .known(result)
        }
        guard raw != .null, metadata != .null, remaining > 0 else {
            return .unresolved
        }
        remaining -= 1
        guard let occurrence = primitive(value: raw, annotation: metadata, index: 0, remaining: &remaining) else {
            return .unresolved
        }
        return .known([occurrence])
    }

    private func primitive(
        value: LosslessJSONValue?, annotation: LosslessJSONValue?, index: Int, remaining: inout Int
    ) -> InheritedInvariantEvaluator.Occurrence? {
        guard value != nil || annotation != nil, value.map(provedPrimitiveValue) ?? true else {
            return nil
        }
        var children: [String: LosslessJSONValue] = [:]
        if let annotation {
            guard let object = annotation.object, !object.isEmpty, object.keys.allSatisfy({ $0 == "id" || $0 == "extension" }),
                  object["id"].map({ $0.string?.isEmpty == false }) ?? true else {
                return nil
            }
            if let extensions = object["extension"] {
                guard let array = extensions.array, !array.isEmpty, array.count <= remaining else {
                    return nil
                }
                remaining -= array.count
                guard array.allSatisfy({ value in
                    guard let extensionObject = value.object, !extensionObject.isEmpty, extensionObject["resourceType"] == nil else {
                        return false
                    }
                    return extensionObject["modifierExtension"] == nil
                }) else {
                    return nil
                }
            }
            children = object
        }
        return .init(index: index, members: children, hasValue: value != nil, representation: .primitive, shape: nil, typeCode: typeCode)
    }

    private func arraySide(_ value: LosslessJSONValue?) -> ArraySide {
        guard let value else {
            return .known([])
        }
        guard let array = value.array, !array.isEmpty else {
            return .unresolved
        }
        return .known(array)
    }

    private func withoutNull(_ value: LosslessJSONValue) -> LosslessJSONValue? {
        value == .null ? nil : value
    }
}
