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
                    guard let object = value.object, InheritedInvariantEvaluator.isUnmodifiedObject(object) else {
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

        init(logical: String, choice: Bool, knownNames: [String], arms: [Arm]) {
            self.logical = logical
            self.choice = choice
            self.knownNames = Set(knownNames)
            self.arms = arms
        }

        func read(
            _ members: [String: LosslessJSONValue], remaining: inout Int, allowEmptyObject: Bool = false
        ) -> ReadResult {
            if choice {
                guard members.count <= 512 else {
                    return .unresolved
                }
                let prefix = "_" + logical
                if members.keys.contains(where: { ($0.hasPrefix(logical) || $0.hasPrefix(prefix)) && !knownNames.contains($0) }) {
                    return .unresolved
                }
            }
            let present = knownNames.filter { members[$0] != nil }
            if present.isEmpty {
                return .known([])
            }
            let matching = arms.filter { members[$0.member.name] != nil || members[$0.member.metadataName] != nil }
            guard matching.count == 1, let arm = matching.first,
                  present.allSatisfy({ $0 == arm.member.name || $0 == arm.member.metadataName }) else {
                return .unresolved
            }
            return arm.read(members, remaining: &remaining, allowEmptyObject: allowEmptyObject)
        }
    }

    struct Shape: Sendable {
        let children: [Int]
        let knownNames: Set<String>

        init(children: [Int], knownNames: [String]) {
            self.children = children
            self.knownNames = Set(knownNames)
        }
    }

    struct Field: Sendable {
        let parents: [Int]
        let target: Int
        let sliceURL: String?
        let identifierSliceBindingField: Int?
        let choiceType: String?
        let component: ComponentSelection?
        let checks: [Rule]

        init(
            parents: [Int],
            target: Int,
            sliceURL: String? = nil,
            identifierSliceBindingField: Int? = nil,
            choiceType: String? = nil,
            component: ComponentSelection? = nil,
            checks: [Rule]
        ) {
            self.parents = parents
            self.target = target
            self.sliceURL = sliceURL
            self.identifierSliceBindingField = identifierSliceBindingField
            self.choiceType = choiceType
            self.component = component
            self.checks = checks
        }
    }

    struct Profile: Sendable {
        let fields: [Int]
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
        let indices: [Int]
        let occurrence: Occurrence
    }

    enum LocatedResult {
        case known([Located])
        case unresolved
    }

    struct Evaluation {
        let componentModifierContextIsKnown: Bool
        var findings: [InheritedInvariantFinding] = []
        var unresolved: [Int] = []
        var notApplicable: [Int] = []
    }

    enum OutcomeRead {
        case known([[Bool]])
        case unresolved
    }

    struct ChildCounts {
        var nonID = 0
        var extensionCount = 0
        var valueCount = 0
    }

    fileprivate static func isUnmodifiedObject(_ object: [String: LosslessJSONValue]) -> Bool {
        object["resourceType"] == nil && object["modifierExtension"] == nil
    }

    static func evaluate(
        _ root: [String: LosslessJSONValue],
        profile: Profile,
        canonicalIdentity: String,
        remaining: inout Int
    ) -> Evaluation {
        var modifierBudget = StructuralRuleEvaluator.occurrenceBudget
        let hasComponentFields = profile.fields.contains {
            GeneratedProfileValidation.inheritedInvariantFields[$0].component != nil
        }
        let componentModifierContextIsKnown = hasComponentFields
            && StructuralRuleEvaluator.modifierContextIsKnown(.object(root), remaining: &modifierBudget)
        var result = Evaluation(componentModifierContextIsKnown: componentModifierContextIsKnown)
        for index in profile.fields {
            let field = GeneratedProfileValidation.inheritedInvariantFields[index]
            guard field.component == nil || componentModifierContextIsKnown,
                  case .known(let occurrences) = locate(field, root: root, remaining: &remaining) else {
                result.unresolved += field.checks.map(\.id)
                continue
            }
            guard !occurrences.isEmpty else {
                result.notApplicable += field.checks.map(\.id)
                continue
            }
            guard case .known(let outcomes) = evaluateOccurrences(occurrences, checks: field.checks, remaining: &remaining) else {
                result.unresolved += field.checks.map(\.id)
                continue
            }
            for (rule, passes) in zip(field.checks, outcomes) {
                let identity = ProfileRuleIdentity.bound(id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: canonicalIdentity)
                for (occurrence, passed) in zip(occurrences, passes) {
                    result.findings.append(.init(rule: identity, occurrenceIndices: occurrence.indices, passed: passed))
                }
            }
        }
        return result
    }

    static func locate(
        _ field: Field, root: [String: LosslessJSONValue], remaining: inout Int, includeTarget: Bool = true
    ) -> LocatedResult {
        let rootOccurrence = Occurrence(index: 0, members: root, hasValue: false, representation: .object, shape: nil, typeCode: nil)
        var located = [Located(indices: [], occurrence: rootOccurrence)]
        for (position, index) in (includeTarget ? field.parents + [field.target] : field.parents).enumerated() {
            let member = GeneratedProfileValidation.inheritedInvariantMembers[index]
            var next: [Located] = []
            for parent in located {
                guard case .known(let occurrences) = member.read(
                    parent.occurrence.members, remaining: &remaining, allowEmptyObject: position == field.parents.count
                ) else {
                    return .unresolved
                }
                let selected: [Occurrence]
                if position == 0, let bindingIndex = field.identifierSliceBindingField {
                    guard let selector = GeneratedProfileValidation.requiredBindingFields[bindingIndex].identifierSlice,
                          case .known(let matching) = selector.select(occurrences, remaining: &remaining, members: { $0.members }) else {
                        return .unresolved
                    }
                    selected = matching
                } else if position == 0, let component = field.component {
                    guard case .known(let matching) = component.select(occurrences, remaining: &remaining) else {
                        return .unresolved
                    }
                    selected = matching
                } else if position == 0, let choiceType = field.choiceType {
                    selected = occurrences.filter { $0.typeCode == choiceType }
                } else {
                    selected = occurrences
                }
                next += selected.map { .init(indices: parent.indices + [$0.index], occurrence: $0) }
            }
            located = next
            if located.isEmpty { break }
        }
        if let sliceURL = field.sliceURL {
            return selectURLSlice(located, url: sliceURL)
        }
        return .known(located)
    }
}

extension InheritedInvariantEvaluator {
    private static func evaluateOccurrences(
        _ occurrences: [Located], checks: [Rule], remaining: inout Int
    ) -> OutcomeRead {
        var outcomes = Array(repeating: [Bool](), count: checks.count)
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
            for (index, rule) in checks.enumerated() {
                switch rule.predicate {
                case .element:
                    outcomes[index].append(occurrence.hasValue || counts.nonID > 0)
                case .extensionXOR:
                    guard occurrence.representation == .object else {
                        return .unresolved
                    }
                    outcomes[index].append((counts.extensionCount > 0) != (counts.valueCount > 0))
                }
            }
        }
        return .known(outcomes)
    }

    static func countChildren(
        _ members: [String: LosslessJSONValue], shape: Int, remaining: inout Int, validateDescendants: Bool = false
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
            if validateDescendants && !occurrences.allSatisfy({ occurrence in
                occurrence.shape.map {
                    countChildren(occurrence.members, shape: $0, remaining: &remaining, validateDescendants: true) != nil
                } ?? true
            }) {
                return nil
            }
            if child.logical != "id" { result.nonID += occurrences.count }
            if child.logical == "extension" { result.extensionCount = occurrences.count }
            if child.logical == "value" { result.valueCount = occurrences.count }
        }
        return result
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
        if raw == nil && metadata == nil {
            return .known([])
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
            guard let object = annotation.object, !object.isEmpty, Set(object.keys).isSubset(of: ["id", "extension"]),
                  object["id"].map({ $0.string?.isEmpty == false }) ?? true else {
                return nil
            }
            if let extensions = object["extension"] {
                guard let array = extensions.array, !array.isEmpty, array.count <= remaining else {
                    return nil
                }
                remaining -= array.count
                guard array.allSatisfy({ value in
                    value.object.map { !$0.isEmpty && InheritedInvariantEvaluator.isUnmodifiedObject($0) } == true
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

    /// A bounded lexical subset establishes an actual typed value; other representations defer.
    private func provedPrimitiveValue(_ value: LosslessJSONValue) -> Bool {
        guard member.wireKind.matches(value) else {
            return false
        }
        switch typeCode {
        case "boolean":
            return true
        case "integer", "unsignedInt", "positiveInt":
            return provedInteger(value)
        case "decimal":
            guard case .number(let lexeme) = value, lexeme.utf8.prefix(65).count <= 64 else {
                return false
            }
            return lexeme.utf8.allSatisfy { (48...57).contains($0) || $0 == 45 || $0 == 46 }
        default:
            guard let text = value.string else {
                return false
            }
            return provedString(text)
        }
    }

    private func provedInteger(_ value: LosslessJSONValue) -> Bool {
        guard case .number(let lexeme) = value, lexeme.utf8.prefix(12).count <= 11,
              let integer = Int32(lexeme) else {
            return false
        }
        if typeCode == "integer" {
            return true
        }
        return !lexeme.hasPrefix("-") && (typeCode == "positiveInt" ? integer > 0 : integer >= 0)
    }

    private func provedString(_ value: String) -> Bool {
        if typeCode == "dateTime" || typeCode == "instant" {
            guard case .exact = WrittenFHIRInstant.parse(value) else {
                return false
            }
            return true
        }
        guard value.utf8.prefix(4097).count <= 4096, !value.isEmpty else {
            return false
        }
        switch typeCode {
        case "id":
            return value.utf8.prefix(65).count <= 64 && value.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
            }
        case "code":
            return value.utf8.allSatisfy { (33...126).contains($0) }
        case "uri", "url", "canonical":
            // A plain absolute HTTP(S) URI is an unambiguous supported literal subset.
            return InheritedInvariantEvaluator.literalAbsoluteURL(value)
        case "string", "markdown":
            return value.unicodeScalars.allSatisfy {
                let code = $0.value
                return code == 9 || code == 10 || code == 13 || code == 32
                    || (code > 32 && !(0x7F...0x9F).contains(code) && !$0.properties.isWhitespace && code != 0xFFFE && code != 0xFFFF)
            }
        default:
            return false
        }
    }
}
