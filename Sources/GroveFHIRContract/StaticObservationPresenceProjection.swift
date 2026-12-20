//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime


/// Projects only the exact physical occurrences read by the generated presence expressions.
enum StaticObservationPresenceProjection {
    private typealias Generated = GeneratedStaticObservationPresenceInvariants
    private typealias Member = InheritedInvariantEvaluator.Member
    private typealias Occurrence = InheritedInvariantEvaluator.Occurrence

    struct Focus {
        let node: FHIRPathNode
        let indices: AdmissionOccurrencePath
    }

    static func read(
        _ index: Int, _ object: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> [InheritedInvariantEvaluator.Occurrence] {
        try readMember(GeneratedProfileValidation.inheritedInvariantMembers[index], object, remaining: &remaining)
    }

    private static func readMember(
        _ member: Member, _ object: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> [Occurrence] {
        try Task.checkCancellation()
        guard case .known(let values) = member.read(object, remaining: &remaining) else {
            throw FHIRPathEvaluationError.unsupported("Unproved static invariant occurrence")
        }
        return values
    }

    private static func read(
        _ index: Int?, prototype: Int, _ object: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> [Occurrence] {
        let base = GeneratedProfileValidation.inheritedInvariantMembers[prototype]
        // A prohibited or unsupported arm can establish absence only.
        let member = index.map { GeneratedProfileValidation.inheritedInvariantMembers[$0] }
            ?? Member(logical: base.logical, choice: base.choice, knownNames: Array(base.knownNames), arms: [])
        let occurrences = try readMember(member, object, remaining: &remaining)
        for occurrence in occurrences {
            try proveOccurrence(occurrence, remaining: &remaining)
        }
        return occurrences
    }

    static func proveOccurrence(
        _ occurrence: InheritedInvariantEvaluator.Occurrence, remaining: inout Int, requireLiteralPrimitiveExtensionPayload: Bool = false
    ) throws {
        try Task.checkCancellation()
        guard !StructuralRuleEvaluator.hasUnprovedModifierContext(occurrence.members) else {
            throw FHIRPathEvaluationError.unsupported("Unproved observation occurrence modifiers")
        }
        guard occurrence.representation == .primitive else {
            return
        }
        // The shared reader proves the scalar and its paired metadata. An extension-only
        // primitive is a present FHIRPath element; an id-only placeholder does not prove it.
        let extensions = occurrence.members["extension"]?.array ?? []
        guard occurrence.hasValue || !extensions.isEmpty else {
            throw FHIRPathEvaluationError.unsupported("Unproved empty primitive")
        }
        for value in extensions {
            try provePrimitiveExtension(value, remaining: &remaining, requireLiteralPrimitivePayload: requireLiteralPrimitiveExtensionPayload)
        }
    }

    private static func provePrimitiveExtension(
        _ value: LosslessJSONValue, remaining: inout Int, requireLiteralPrimitivePayload: Bool
    ) throws {
        // Prove simple value-bearing extensions with the same bounded datatype readers.
        // Nested extensions and their unknown payload shapes defer.
        let valueMember = GeneratedProfileValidation.inheritedInvariantMembers[Generated.extensionValueMember]
        let url = InheritedInvariantEvaluator.Arm(
            name: "url", repeating: false, wireKind: .string, representation: .primitive, typeCode: "uri", shape: nil
        )
        guard let object = value.object, object.count <= 512,
              object["id"].map({ $0.string?.isEmpty == false }) ?? true,
              object["_url"] == nil, object.keys.allSatisfy({ $0 == "id" || $0 == "url" || valueMember.knownNames.contains($0) }),
              case .known(let urls) = url.read(object, remaining: &remaining, allowEmptyObject: false),
              urls.count == 1, urls[0].hasValue,
              let payload = try readMember(valueMember, object, remaining: &remaining).first,
              payload.members["implicitRules"] == nil, payload.members["modifierExtension"] == nil,
              payload.representation != .primitive || (payload.hasValue && payload.members.isEmpty),
              !requireLiteralPrimitivePayload || (payload.representation == .primitive
                  && object["url"]?.string.map(InheritedInvariantEvaluator.literalAbsoluteURL) == true) else {
            throw FHIRPathEvaluationError.unsupported("Unproved primitive extension")
        }
    }

    private static func marker(_ values: [Occurrence]) -> FHIRPathNode? {
        values.isEmpty ? nil : .object([:])
    }

    static func root(
        _ root: [String: LosslessJSONValue],
        layout: GeneratedStaticObservationPresenceInvariants.Layout,
        includeComponents: Bool,
        remaining: inout Int
    ) throws -> Focus {
        let valuePrototype = GeneratedStaticMobileObservationInvariants.obs7ValueMember
        let componentPrototype = GeneratedStaticMobileObservationInvariants.obs7ComponentMember
        // Generated layouts also carry the stable prototypes for missing or unsupported members.
        var projected: [String: FHIRPathNode] = [:]
        projected["value"] = try marker(read(layout.value, prototype: valuePrototype, root, remaining: &remaining))
        projected["dataAbsentReason"] = try marker(read(layout.absent, prototype: Generated.absentMember, root, remaining: &remaining))
        if includeComponents {
            projected["hasMember"] = try marker(read(layout.hasMember, prototype: Generated.hasMember, root, remaining: &remaining))
            let components = try read(layout.component, prototype: componentPrototype, root, remaining: &remaining)
            projected["component"] = .array(try components.map { component in
                var children: [String: FHIRPathNode] = [:]
                children["value"] = try marker(read(
                    layout.componentValue, prototype: valuePrototype, component.members, remaining: &remaining
                ))
                children["dataAbsentReason"] = try marker(read(
                    layout.componentAbsent, prototype: Generated.absentMember, component.members, remaining: &remaining
                ))
                return .object(children)
            })
        }
        return Focus(node: .object(projected), indices: .init())
    }

    static func ranges(
        _ root: [String: LosslessJSONValue], quantityMember: Int?, remaining: inout Int
    ) throws -> [Focus] {
        let ranges = try read(Generated.rangeMember, prototype: Generated.rangeMember, root, remaining: &remaining)
        var result: [Focus] = []
        for range in ranges {
            if let quantityMember {
                let quantities = try read(quantityMember, prototype: quantityMember, range.members, remaining: &remaining)
                for quantity in quantities {
                    var projected: [String: FHIRPathNode] = [:]
                    projected["comparator"] = try marker(read(
                        Generated.comparatorMember, prototype: Generated.comparatorMember, quantity.members, remaining: &remaining
                    ))
                    guard let path = AdmissionOccurrencePath().appending(range.index)?.appending(quantity.index) else {
                        throw FHIRPathEvaluationError.unsupported("Unproved range occurrence index")
                    }
                    result.append(.init(node: .object(projected), indices: path))
                }
            } else {
                var projected: [String: FHIRPathNode] = [:]
                for (name, index) in [("low", Generated.lowMember), ("high", Generated.highMember), ("text", Generated.textMember)] {
                    projected[name] = try marker(read(index, prototype: index, range.members, remaining: &remaining))
                }
                guard let path = AdmissionOccurrencePath().appending(range.index) else {
                    throw FHIRPathEvaluationError.unsupported("Unproved range occurrence index")
                }
                result.append(.init(node: .object(projected), indices: path))
            }
        }
        return result
    }
}
