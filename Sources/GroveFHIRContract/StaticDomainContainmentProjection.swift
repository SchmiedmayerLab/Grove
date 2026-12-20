//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime


/// Physical child projection for the three error-level DomainResource containment rules.
enum StaticDomainContainmentProjection {
    enum Context: Equatable, Sendable {
        case nested, version, security
    }

    private struct Resource {
        let members: [String: LosslessJSONValue]
        let isDomain: Bool
    }

    private static let containedMember = StructuralRuleEvaluator.Member(name: "contained", repeating: true, wireKind: .object)
    private static let metaMember = InheritedInvariantEvaluator.Arm(
        name: "meta", repeating: false, wireKind: .object, representation: .object, typeCode: "Meta", shape: nil
    )
    private static let versionMember = InheritedInvariantEvaluator.Arm(
        name: "versionId", repeating: false, wireKind: .string, representation: .primitive, typeCode: "id", shape: nil
    )
    private static let updatedMember = InheritedInvariantEvaluator.Arm(
        name: "lastUpdated", repeating: false, wireKind: .string, representation: .primitive, typeCode: "instant", shape: nil
    )
    private static let securityMember = InheritedInvariantEvaluator.Arm(
        name: "security", repeating: true, wireKind: .object, representation: .object, typeCode: "Coding", shape: nil
    )

    static func project(
        _ root: [String: LosslessJSONValue], context: Context, resourceKinds: [String: Bool], remaining: inout Int
    ) throws -> FHIRPathNode {
        let parent = try resource(root, kinds: resourceKinds)
        guard parent.isDomain else {
            throw FHIRPathEvaluationError.unsupported("Unproved DomainResource root")
        }
        let children = try contained(parent, kinds: resourceKinds, remaining: &remaining)
        var projected: [FHIRPathNode] = []
        for child in children {
            try Task.checkCancellation()
            var fields: [String: FHIRPathNode] = [:]
            switch context {
            case .nested:
                let nested = try contained(child, kinds: resourceKinds, remaining: &remaining)
                if !nested.isEmpty {
                    fields["contained"] = .array(nested.map { _ in .object([:]) })
                }
            case .version, .security:
                if let meta = try metadata(child.members, context: context, remaining: &remaining) {
                    fields["meta"] = meta
                }
            }
            projected.append(.object(fields))
        }
        return .object(["contained": .array(projected)])
    }

    private static func resource(_ members: [String: LosslessJSONValue], kinds: [String: Bool]) throws -> Resource {
        guard let type = members["resourceType"]?.string, type.utf8.prefix(65).count <= 64,
              type.utf8.allSatisfy({ $0 < 128 }), let isDomain = kinds[type],
              members["_resourceType"] == nil, members["implicitRules"] == nil, members["_implicitRules"] == nil,
              members["modifierExtension"] == nil, members["_modifierExtension"] == nil else {
            throw FHIRPathEvaluationError.unsupported("Unproved contained resource")
        }
        return Resource(members: members, isDomain: isDomain)
    }

    private static func contained(
        _ parent: Resource, kinds: [String: Bool], remaining: inout Int
    ) throws -> [Resource] {
        try Task.checkCancellation()
        // Binary, Bundle and Parameters have no contained member in their core snapshots.
        if !parent.isDomain {
            guard parent.members["contained"] == nil, parent.members["_contained"] == nil else {
                throw FHIRPathEvaluationError.unsupported("Unproved nested resource path")
            }
            return []
        }
        guard case .known(let values) = containedMember.occurrences(in: parent.members, remaining: &remaining) else {
            throw FHIRPathEvaluationError.unsupported("Unproved contained collection")
        }
        return try values.map { value in
            try Task.checkCancellation()
            guard let members = value.object else {
                throw FHIRPathEvaluationError.unsupported("Unproved contained occurrence")
            }
            return try resource(members, kinds: kinds)
        }
    }

    private static func metadata(
        _ resource: [String: LosslessJSONValue], context: Context, remaining: inout Int
    ) throws -> FHIRPathNode? {
        guard case .known(let values) = metaMember.read(resource, remaining: &remaining, allowEmptyObject: false) else {
            throw FHIRPathEvaluationError.unsupported("Unproved contained metadata")
        }
        guard let meta = values.first else {
            return nil
        }
        guard meta.members["implicitRules"] == nil, meta.members["_implicitRules"] == nil, meta.members["_modifierExtension"] == nil else {
            throw FHIRPathEvaluationError.unsupported("Unproved Meta shape")
        }
        var fields: [String: FHIRPathNode] = [:]
        if context == .version {
            fields["versionId"] = try primitive(versionMember, meta.members, remaining: &remaining)
            fields["lastUpdated"] = try primitive(updatedMember, meta.members, remaining: &remaining)
        } else {
            guard case .known(let labels) = securityMember.read(meta.members, remaining: &remaining, allowEmptyObject: false),
                  labels.allSatisfy({
                      $0.members["implicitRules"] == nil && $0.members["_implicitRules"] == nil && $0.members["_modifierExtension"] == nil
                  }) else {
                throw FHIRPathEvaluationError.unsupported("Unproved security label")
            }
            fields["security"] = .array(labels.map { _ in .object([:]) })
        }
        return .object(fields)
    }

    private static func primitive(
        _ arm: InheritedInvariantEvaluator.Arm, _ object: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> FHIRPathNode? {
        guard case .known(let values) = arm.read(object, remaining: &remaining, allowEmptyObject: false) else {
            throw FHIRPathEvaluationError.unsupported("Unproved contained primitive")
        }
        guard let value = values.first else {
            return nil
        }
        // A present primitive companion requires its own typed extension proof.
        // In particular, extension-only metadata never becomes affirmative absence.
        guard value.hasValue, value.members.isEmpty else {
            throw FHIRPathEvaluationError.unsupported("Unproved contained primitive companion")
        }
        return .object([:])
    }
}
