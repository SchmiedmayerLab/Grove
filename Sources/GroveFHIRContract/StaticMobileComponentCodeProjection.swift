//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime


/// Exact obs-7 projection for the selected mobile heart-rate snapshot.
enum StaticMobileComponentCodeProjection {
    private typealias Generated = GeneratedStaticMobileObservationInvariants

    static func project(_ root: [String: LosslessJSONValue], remaining: inout Int) throws -> FHIRPathNode {
        let values = try read(Generated.obs7ValueMember, root, remaining: &remaining)
        // The expression reads only the presence of the selected Quantity arm.
        guard let value = values.first else {
            return .object([:])
        }
        guard value.members["implicitRules"] == nil else {
            throw FHIRPathEvaluationError.unsupported("Unproved obs-7 value shape")
        }
        let components = try read(Generated.obs7ComponentMember, root, remaining: &remaining)
        var projected: [String: FHIRPathNode] = ["valueQuantity": .object([:])]
        guard !components.isEmpty else {
            return .object(projected)
        }
        let rootCodings = try codings(root, remaining: &remaining)
        projected["code"] = .object(["coding": .array(rootCodings)])
        var nodes: [FHIRPathNode] = []
        for component in components {
            let codes = try codings(component.members, remaining: &remaining)
            // Charge repeated root traversal, cross-product comparisons and result deduplication.
            // Each Coding is at most three bounded strings, with no arbitrary nested equality.
            let (width, widthOverflow) = rootCodings.count.addingReportingOverflow(codes.count)
            let (comparisons, comparisonOverflow) = width.multipliedReportingOverflow(by: codes.count)
            let (cost, costOverflow) = comparisons.addingReportingOverflow(rootCodings.count)
            guard !widthOverflow, !comparisonOverflow, !costOverflow, cost <= remaining else {
                throw FHIRPathEvaluationError.unsupported("obs-7 comparison budget exhausted")
            }
            remaining -= cost
            nodes.append(.object(["code": .object(["coding": .array(codes)])]))
        }
        projected["component"] = .array(nodes)
        return .object(projected)
    }

    private static func read(
        _ index: Int, _ object: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> [InheritedInvariantEvaluator.Occurrence] {
        try Task.checkCancellation()
        let member = GeneratedProfileValidation.inheritedInvariantMembers[index]
        guard case .known(let values) = member.read(object, remaining: &remaining) else {
            throw FHIRPathEvaluationError.unsupported("Unproved obs-7 occurrence")
        }
        return values
    }

    private static func codings(_ parent: [String: LosslessJSONValue], remaining: inout Int) throws -> [FHIRPathNode] {
        guard parent["implicitRules"] == nil,
              let concept = try read(Generated.obs7CodeMember, parent, remaining: &remaining).first,
              concept.members["implicitRules"] == nil else {
            throw FHIRPathEvaluationError.unsupported("Unproved obs-7 CodeableConcept")
        }
        return try read(Generated.obs7CodingMember, concept.members, remaining: &remaining).map { coding in
            try Task.checkCancellation()
            return try literalCoding(coding.members, remaining: &remaining)
        }
    }

    private static func literalCoding(
        _ members: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> FHIRPathNode {
        // Preserve every child of the proved literal Coding. Other members, metadata and
        // canonically equivalent Unicode spellings require a separate equality proof.
        guard members.count <= 3, ScalarObservationProfileValidation.isLiteralCoding(.object(members)) else {
            throw FHIRPathEvaluationError.unsupported("Unproved obs-7 Coding shape")
        }
        var fields: [String: FHIRPathNode] = [:]
        for (name, type) in [("system", "uri"), ("code", "code"), ("display", "string")] where members[name] != nil {
            let arm = InheritedInvariantEvaluator.Arm(
                name: name, repeating: false, wireKind: .string, representation: .primitive, typeCode: type, shape: nil
            )
            guard case .known(let values) = arm.read(members, remaining: &remaining, allowEmptyObject: false),
                  values.count == 1, values[0].hasValue, let text = members[name]?.string,
                  text.utf8.allSatisfy({ (32...126).contains($0) }) else {
                throw FHIRPathEvaluationError.unsupported("Unproved obs-7 primitive")
            }
            fields[name] = .string(text)
        }
        return .object(fields)
    }
}
