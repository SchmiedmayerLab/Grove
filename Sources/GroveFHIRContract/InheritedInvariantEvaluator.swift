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
        private let ordinary: Bool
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
                let arm = arms[0]
                guard members[arm.member.name] != nil || members[arm.member.metadataName] != nil else {
                    return .known([])
                }
                return arm.read(members, remaining: &remaining, allowEmptyObject: allowEmptyObject)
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

    struct Evaluation {
        var mappedIdentifiers = 0
        var findings: [InheritedInvariantFinding] = []
        var conditionalCardinalityFindings: [StructuralProfileEvidence.Finding] = []
        var presentTypeFindings: [StructuralProfileEvidence.Finding] = []
        var ordinaryTypes = StructuralRuleEvaluator.OrdinaryTypeEvidence()
        var unresolved: [Int] = []
        var notApplicable: [Int] = []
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
        ordinaryTypes: [Int: Int] = [:]
    ) -> Evaluation {
        var result = Evaluation()
        var identifierDiscriminators = IdentifierDiscriminators()
        var ordinaryCache = StructuralRuleEvaluator.OrdinaryTypeCache()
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
            ordinaryCache.begin(ordinaryTypes[index], field: field)
            guard case .known(let outcomes) = evaluateOccurrences(
                occurrences,
                checks: field.checks,
                remaining: &remaining,
                detailed: true,
                literalStringWitness: &literalStringWitness,
                onOccurrence: ordinaryCache.active ? { ordinaryCache.observe($0) } : nil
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
            if literalStringWitness, remaining > 0 {
                result.appendIdentifierLiteral(valueType, count: occurrences.count, canonicalProfile: canonicalIdentity)
            }
            ordinaryCache.recordIfProven(
                occurrences, outcomes: outcomes, remaining: remaining, canonicalProfile: canonicalIdentity, into: &result.ordinaryTypes
            )
            result.appendInherited(outcomes, checks: field.checks, canonicalProfile: canonicalIdentity)
        }
        return result
    }
}

extension InheritedInvariantEvaluator.Evaluation {
    mutating func appendIdentifierLiteral(_ id: Int?, count: Int, canonicalProfile: String) {
        guard !Task.isCancelled, let id, let canonicalRule = GeneratedProfileValidation.identifierValueTypeRules[id] else {
            return
        }
        let identity = ProfileRuleIdentity.bound(id: id, canonicalRule: canonicalRule, canonicalProfile: canonicalProfile)
        presentTypeFindings.append(.init(rule: identity, passed: true, occurrenceCount: count, parentIndices: [], failedOccurrenceIndices: []))
    }

    mutating func appendInherited(
        _ outcomes: [InheritedInvariantEvaluator.FieldOutcome], checks: [InheritedInvariantEvaluator.Rule], canonicalProfile: String
    ) {
        // Preserve the detailed API's rule-major, occurrence-minor order.
        for rule in checks {
            let identity = ProfileRuleIdentity.bound(id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: canonicalProfile)
            for outcome in outcomes where outcome.rule.id == rule.id {
                findings.append(.init(rule: identity, occurrenceIndices: outcome.indices.indices, passed: outcome.passed))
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
                guard array.allSatisfy({ $0.object?.isEmpty == false && $0.object?["resourceType"] == nil }) else {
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
    func provedPrimitiveValue(_ value: LosslessJSONValue) -> Bool {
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
        case "dateTime", "instant":
            guard let text = value.string, text.utf8.prefix(4097).count <= 4096 else {
                return false
            }
            if case .exact = WrittenFHIRInstant.parse(text) {
                return true
            }
            return false
        default:
            guard let text = value.string else {
                return false
            }
            return typeCode == "base64Binary" ? Self.canonicalBase64(text) : provedString(text)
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
            return (value.hasPrefix("https://") || value.hasPrefix("http://"))
                && value.utf8.allSatisfy { (33...126).contains($0) } && value.count > (value.hasPrefix("https://") ? 8 : 7)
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
