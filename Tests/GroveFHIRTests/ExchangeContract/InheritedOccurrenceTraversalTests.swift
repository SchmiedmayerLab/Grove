//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct InheritedOccurrenceTraversalTests {
    private typealias Evaluator = InheritedInvariantEvaluator
    private typealias Object = [String: LosslessJSONValue]

    private struct OccurrenceEvidence: Equatable {
        let path: [Int]
        let index: Int
        let members: Object
        let hasValue: Bool
        let representation: Evaluator.Representation
        let shape: Int?
        let typeCode: String?

        init(_ occurrence: Evaluator.Occurrence, path: [Int] = []) {
            self.path = path
            index = occurrence.index
            members = occurrence.members
            hasValue = occurrence.hasValue
            representation = occurrence.representation
            shape = occurrence.shape
            typeCode = occurrence.typeCode
        }
    }

    private struct Outcome: Equatable {
        let rule: Int
        let indices: [Int]
        let passed: Bool
    }

    // The original signed member reader, confined to the regression oracle.
    private func referenceRead(
        _ member: Evaluator.Member, root: Object, remaining: inout Int, allowEmptyObject: Bool
    ) -> Evaluator.ReadResult {
        if member.choice {
            guard root.count <= 512 else {
                return .unresolved
            }
            let prefix = "_" + member.logical
            if root.keys.contains(where: { ($0.hasPrefix(member.logical) || $0.hasPrefix(prefix)) && !member.knownNames.contains($0) }) {
                return .unresolved
            }
        }
        let present = member.knownNames.filter { root[$0] != nil }
        if present.isEmpty {
            return .known([])
        }
        let matching = member.arms.filter { root[$0.member.name] != nil || root[$0.member.metadataName] != nil }
        guard matching.count == 1, let arm = matching.first,
              present.allSatisfy({ $0 == arm.member.name || $0 == arm.member.metadataName }) else {
            return .unresolved
        }
        return arm.read(root, remaining: &remaining, allowEmptyObject: allowEmptyObject)
    }

    // nil distinguishes unresolved from a proved empty occurrence array.
    // swiftlint:disable:next discouraged_optional_collection
    private func evidence(_ result: Evaluator.ReadResult) -> [OccurrenceEvidence]? {
        guard case .known(let occurrences) = result else {
            return nil
        }
        return occurrences.map { OccurrenceEvidence($0) }
    }

    // swiftlint:disable:next discouraged_optional_collection
    private func evidence(_ result: Evaluator.LocatedResult) -> [OccurrenceEvidence]? {
        guard case .known(let located) = result else {
            return nil
        }
        return located.map { OccurrenceEvidence($0.occurrence, path: $0.indices.indices) }
    }

    private func sample(_ arm: Evaluator.Arm) -> LosslessJSONValue {
        switch arm.member.wireKind {
        case .string: .string("https://example.org/value")
        case .number: .number("1")
        case .boolean: .boolean(true)
        case .object: .object(["id": .string("one")])
        }
    }

    private func wire(_ value: LosslessJSONValue, repeating: Bool) -> LosslessJSONValue {
        repeating ? .array([value]) : value
    }

    private func controls(_ member: Evaluator.Member) -> [Object] {
        var result: [Object] = [[:], ["unrelated": .string("other")]]
        if member.choice {
            result.append([member.logical + "Unknown": .string("unknown")])
            result.append(["_" + member.logical + "Unknown": .object(["id": .string("only")])])
            result.append(Dictionary(uniqueKeysWithValues: (0..<513).map { ("unknown\($0)", .boolean(true)) }))
        }
        for arm in member.arms.prefix(2) {
            let raw = arm.member.name
            let meta = arm.member.metadataName
            let value = wire(sample(arm), repeating: arm.member.repeating)
            let annotation = wire(.object(["id": .string("only")]), repeating: arm.member.repeating)
            let child: LosslessJSONValue = .object(["url": .string("https://example.org/child")])
            let annotated = wire(.object(["extension": .array([child])]), repeating: arm.member.repeating)
            result += [
                [raw: value], [raw: .null], [meta: annotation], [meta: .null], [raw: value, meta: annotation],
                [raw: wire(.object([:]), repeating: arm.member.repeating)], [raw: .array([.null])], [meta: annotated]
            ]
        }
        if member.arms.count > 1 {
            let first = member.arms[0]
            let second = member.arms[1]
            result.append([
                first.member.name: wire(sample(first), repeating: first.member.repeating),
                second.member.name: wire(sample(second), repeating: second.member.repeating)
            ])
        }
        return result
    }

    @Test
    func generatedMembersMatchSignedReaderAndBudget() {
        for member in GeneratedProfileValidation.inheritedInvariantMembers {
            for root in controls(member) {
                for budget in [0, 1, 4096] {
                    for allowEmpty in [false, true] {
                        var before = budget
                        var after = budget
                        let expected = referenceRead(member, root: root, remaining: &before, allowEmptyObject: allowEmpty)
                        let actual = member.read(root, remaining: &after, allowEmptyObject: allowEmpty)
                        #expect(evidence(actual) == evidence(expected))
                        #expect(after == before)
                    }
                }
            }
        }
    }

    // The original signed field traversal, using the original member selection above.
    // swiftlint:disable:next cyclomatic_complexity
    private func referenceLocate(_ field: Evaluator.Field, root: Object, remaining: inout Int) -> Evaluator.LocatedResult {
        var identifierDiscriminators = Evaluator.IdentifierDiscriminators()
        let rootOccurrence = Evaluator.Occurrence(index: 0, members: root, hasValue: false, representation: .object, shape: nil, typeCode: nil)
        var located = [Evaluator.Located(indices: .init(), occurrence: rootOccurrence)]
        for (position, index) in (field.parents + [field.target]).enumerated() {
            let member = GeneratedProfileValidation.inheritedInvariantMembers[index]
            var next: [Evaluator.Located] = []
            for parent in located {
                guard case .known(let occurrences) = referenceRead(
                    member, root: parent.occurrence.members, remaining: &remaining, allowEmptyObject: position == field.parents.count
                ) else {
                    return .unresolved
                }
                let selected: [Evaluator.Occurrence]
                if let selector = field.fixedCodingSlice, position == selector.position {
                    guard case .known(let matching) = Evaluator.selectFixedCodingSlice(occurrences, selector: selector, remaining: &remaining) else {
                        return .unresolved
                    }
                    selected = matching
                } else if position == 0 {
                    guard case .known(let matching) = Evaluator.selectFirstMember(
                        occurrences,
                        field: field,
                        memberIndex: index,
                        identifierDiscriminators: &identifierDiscriminators,
                        remaining: &remaining
                    ) else {
                        return .unresolved
                    }
                    selected = matching
                } else {
                    selected = occurrences
                }
                for occurrence in selected {
                    guard let path = parent.indices.appending(occurrence.index) else {
                        return .unresolved
                    }
                    next.append(.init(indices: path, occurrence: occurrence))
                }
            }
            located = next
            if located.isEmpty { break }
        }
        if let sliceURL = field.sliceURL {
            return Evaluator.selectURLSlice(located, url: sliceURL)
        }
        return .known(located)
    }

    // swiftlint:disable:next discouraged_optional_collection
    private func outcomes(_ result: Evaluator.LocatedResult, field: Evaluator.Field, remaining: inout Int) -> [Outcome]? {
        guard case .known(let located) = result,
              case .known(let outcomes) = Evaluator.evaluateOccurrences(located, checks: field.checks, remaining: &remaining, detailed: true) else {
            return nil
        }
        return outcomes.map { Outcome(rule: $0.rule.id, indices: $0.indices.indices, passed: $0.passed) }
    }

    private func verify(_ root: Object, fields: [Int], budget: Int) {
        var before = budget
        var after = budget
        var cache = Evaluator.ParentCache()
        var identifierDiscriminators = Evaluator.IdentifierDiscriminators()
        for index in fields {
            let field = GeneratedProfileValidation.inheritedInvariantFields[index]
            let expected = referenceLocate(field, root: root, remaining: &before)
            let actual = Evaluator.locate(
                field, root: root, identifierDiscriminators: &identifierDiscriminators, remaining: &after, parentCache: &cache
            )
            #expect(evidence(expected) == evidence(actual))
            #expect(after == before)
            let expectedOutcomes = outcomes(expected, field: field, remaining: &before)
            let actualOutcomes = outcomes(actual, field: field, remaining: &after)
            #expect(actualOutcomes == expectedOutcomes)
            #expect(after == before)
        }
    }

    @Test
    func inheritedParentReusePreservesPhysicalOrderAndEveryBudgetDebit() throws {
        for (source, adapter): (String, ScalarObservationProfileValidation.Adapter) in [
            (WearableProfileValidatorTests.mobile, .mobile),
            (WearableProfileValidatorTests.healthKit, .healthKit),
            (WearableProfileValidatorTests.withings, .withings)
        ] {
            let root = try #require(LosslessJSONValue(parsing: Data(source.utf8)).object)
            let plan = try #require(HeartRateAdmission.makePlan(adapter: adapter))
            var malformed = root
            malformed["component"] = .array([.object(["id": .string("only")]), .null])
            var repeated = root
            repeated["referenceRange"] = .array([.object(["id": .string("only")]), .object(["text": .string("range")])])
            repeated["component"] = .array([.object(["code": .object(["text": .string("one")])]), .object(["id": .string("two")])])
            repeated["_issued"] = .object(["id": .string("metadata")])
            var badChoice = repeated
            badChoice["valueString"] = .string("ambiguous")
            for input in [root, malformed, repeated, badChoice] {
                for budget in [0, 1, 4, 16, 64, 256, 4096] {
                    verify(input, fields: plan.inherited, budget: budget)
                }
            }
        }
    }
}

extension InheritedOccurrenceTraversalTests {
    @Test
    func selectedIdentifierParentsPreserveSliceOrderAndBudget() throws {
        let root = try #require(LosslessJSONValue(parsing: Data(WearableProfileValidatorTests.mobile.utf8)).object)
        let identifiers = try #require(root["identifier"]?.array)
        let first = try #require(identifiers.first)
        let last = try #require(identifiers.last)
        let generated = GeneratedProfileValidation.inheritedInvariantFields
        let fields = generated.indices.filter { index in
            let field = generated[index]
            return field.parents.count == 1 && GeneratedProfileValidation.inheritedInvariantMembers[field.parents[0]].logical == "identifier"
                && (field.identifierSliceBindingField == 40 || field.identifierSliceBindingField == 41)
        }
        let firstSlice = fields.filter { generated[$0].identifierSliceBindingField == 40 && !generated[$0].identifierExtensionSlice }
        let secondSlice = fields.filter { generated[$0].identifierSliceBindingField == 41 && !generated[$0].identifierExtensionSlice }
        let firstTarget = try #require(firstSlice.first)
        let secondTarget = try #require(secondSlice.first)
        let ordinary = try #require(generated.indices.first {
            generated[$0].parents == generated[firstTarget].parents && generated[$0].target == generated[firstTarget].target
                && generated[$0].identifierSliceBindingField == nil && !generated[$0].identifierExtensionSlice
                && generated[$0].componentPattern == nil && generated[$0].choiceType == nil && generated[$0].fixedCodingSlice == nil
        })
        let extensionTarget = try #require(fields.first { generated[$0].identifierExtensionSlice })
        let sequence = [ordinary] + firstSlice + [secondTarget, extensionTarget, firstTarget, ordinary] + secondSlice + [firstTarget, firstTarget]
        var modifier = try #require(first.object)
        modifier["modifierExtension"] = .array([.object(["url": .string("https://example.org/unknown")])])
        var failedChild = try #require(first.object)
        failedChild["period"] = .object(["id": .string("only")])
        var controls: [Object] = [root]
        let cases: [[LosslessJSONValue]] = [
            [last], [last, first], [first, last, first], [last, .object(failedChild)], [first, .null], [.object(modifier), last], []
        ]
        for values in cases {
            var input = root
            input["identifier"] = .array(values)
            controls.append(input)
        }
        var absent = root
        absent.removeValue(forKey: "identifier")
        controls.append(absent)
        var companion = root
        companion["_identifier"] = .array([.object(["id": .string("annotation")]), .null])
        controls.append(companion)
        for input in controls {
            for budget in Array(0...64) + [128, 256, 4096] {
                verify(input, fields: sequence, budget: budget)
            }
        }
    }
}

extension InheritedOccurrenceTraversalTests {
    private static let fixedCodingObservation = #"""
    {"resourceType":"Observation","status":"final","category":[
      {"coding":[{"system":"http://terminology.hl7.org/CodeSystem/observation-category","code":"laboratory"}]},
      {"coding":[{"system":"http://terminology.hl7.org/CodeSystem/observation-category","code":"vital-signs"}],"text":"Vitals"},
      {"coding":[{"system":"http://terminology.hl7.org/CodeSystem/observation-category","code":"vital-signs",
                  "extension":[{"url":"https://example.org/coding-note","valueString":"Recorded"}]}],
       "extension":[{"url":"https://example.org/category-note","valueString":"Routine"}]}],
     "code":{"coding":[
       {"system":"http://loinc.org","code":"8310-5","display":"Body temperature"},
       {"system":"http://loinc.org","code":"8867-4","display":"Heart rate"},
       {"system":"http://loinc.org","code":"8867-4","extension":[{"url":"https://example.org/coding-note","valueString":"Recorded"}]}]},
     "subject":{"reference":"Patient/example"},"valueQuantity":{"value":72,"unit":"beats/minute"}}
    """#

    @Test
    func fixedCodingSelectorEqualityIncludesEveryDescriptor() {
        let system = "https://example.org/codes"
        let code = "caf\u{E9}"
        let selector = Evaluator.FixedCodingSlice(system: system, code: code, position: 0, codingExtension: 13, conceptExtension: 13)
        let equal = Evaluator.FixedCodingSlice(system: system, code: code, position: 0, codingExtension: 13, conceptExtension: 13)
        let variants: [Evaluator.FixedCodingSlice] = [
            .init(system: "https://example.org/other", code: code, position: 0, codingExtension: 13, conceptExtension: 13),
            .init(system: system, code: "cafe\u{301}", position: 0, codingExtension: 13, conceptExtension: 13),
            .init(system: system, code: code, position: 1, codingExtension: 13, conceptExtension: 13),
            .init(system: system, code: code, position: 0, codingExtension: 16, conceptExtension: 13),
            .init(system: system, code: code, position: 0, codingExtension: 13, conceptExtension: nil)
        ]
        #expect(selector == equal)
        for variant in variants {
            #expect(selector != variant)
        }
    }

    @Test
    func selectedFixedCodingParentsPreserveSliceOrderAndBudget() throws {
        let root = try #require(LosslessJSONValue(parsing: Data(Self.fixedCodingObservation.utf8)).object)
        let generated = GeneratedProfileValidation.inheritedInvariantFields
        let category = generated.indices.filter { generated[$0].fixedCodingSlice?.code == "vital-signs" }
        let heartRate = generated.indices.filter { generated[$0].fixedCodingSlice?.code == "8867-4" }
        let temperature = generated.indices.filter { generated[$0].fixedCodingSlice?.code == "8310-5" }
        let heartRateChildren = heartRate.filter { generated[$0].parents.count == 2 }
        let temperatureChildren = temperature.filter { generated[$0].parents.count == 2 }
        let firstChild = try #require(heartRateChildren.first)
        let targetSlice = try #require(heartRate.first { generated[$0].parents.count == 1 })
        let ordinary = try #require(generated.indices.first {
            generated[$0].parents == generated[firstChild].parents && generated[$0].fixedCodingSlice == nil
                && generated[$0].identifierSliceBindingField == nil && !generated[$0].identifierExtensionSlice
                && generated[$0].componentPattern == nil && generated[$0].choiceType == nil
        })
        #expect(category.count > 2)
        #expect(heartRateChildren.count > 1)
        #expect(temperatureChildren.count > 1)
        let sequence = category + heartRate + temperatureChildren + [firstChild, targetSlice, firstChild, ordinary, firstChild, firstChild]
        var absent = root
        absent.removeValue(forKey: "category")
        absent.removeValue(forKey: "code")
        let categories = try #require(root["category"]?.array)
        let firstCategory = try #require(categories.first?.object)
        var nonmatching = root
        nonmatching["category"] = .array([.object(firstCategory)])
        let weight: LosslessJSONValue = .object(["system": .string("http://loinc.org"), "code": .string("29463-7")])
        nonmatching["code"] = .object(["coding": .array([weight])])
        var ambiguous = root
        let codings = try #require(firstCategory["coding"]?.array)
        var translated = firstCategory
        translated["coding"] = .array(codings + codings)
        ambiguous["category"] = .array(categories + [.object(translated)])
        var concept = try #require(root["code"]?.object)
        let primaryCodings = try #require(concept["coding"]?.array)
        let localCoding: LosslessJSONValue = .object(["system": .string("urn:oid:1.2.3"), "code": .string("local")])
        concept["coding"] = .array(primaryCodings + [localCoding])
        ambiguous["code"] = .object(concept)
        var incomplete = root
        var lastCoding = try #require(primaryCodings.last?.object)
        lastCoding["extension"] = .array([.object(["url": .string("https://example.org/coding-note")])])
        concept["coding"] = .array(Array(primaryCodings.dropLast()) + [.object(lastCoding)])
        incomplete["code"] = .object(concept)
        for input in [root, absent, nonmatching, ambiguous, incomplete] {
            for budget in Array(0...128) + [256, 512, 4096] {
                verify(input, fields: sequence, budget: budget)
            }
        }
    }
}
