//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension StructuralRuleEvaluator {
    struct DeviceLiteralPlan: Sendable {
        enum Kind: Hashable, Sendable {
            case deviceName, version
        }

        struct Check: Sendable {
            let id: Int
            let child: Bool
            let invariant: Bool
        }

        let kind: Kind
        let checks: [Check]
    }

    /// One complete literal subset per physical Device BackboneElement, shared by aggregate and named nodes.
    /// The independent proof budget leaves existing absence and populated-cardinality debits intact.
    struct DeviceLiteralCache {
        private struct Key: Hashable {
            let kind: DeviceLiteralPlan.Kind
            let index: Int
        }

        private static let string = InheritedInvariantEvaluator.Arm(
            name: "value", repeating: false, wireKind: .string, representation: .primitive, typeCode: "string", shape: nil
        )
        private static let code = InheritedInvariantEvaluator.Arm(
            name: "code", repeating: false, wireKind: .string, representation: .primitive, typeCode: "code", shape: nil
        )
        private var proofs: [Key: Bool] = [:]
        var remaining = StructuralRuleEvaluator.occurrenceBudget

        static func charge(_ count: Int, remaining: inout Int) -> Bool {
            guard remaining > count, count > 0, !Task.isCancelled else {
                remaining = 0
                return false
            }
            remaining -= count
            return true
        }

        static func proveConcept(_ value: LosslessJSONValue, remaining: inout Int) -> Bool {
            // A single complete literal Coding is the supported CodeableConcept subset.
            guard let concept = value.object, concept.count == 1, charge(2, remaining: &remaining),
                  let coding = concept["coding"]?.array, coding.count == 1,
                  let members = coding[0].object, (2...5).contains(members.count), charge(members.count + 1, remaining: &remaining),
                  let system = members["system"]?.string, let code = members["code"], Self.code.provedPrimitiveValue(code),
                  InheritedInvariantEvaluator.literalAbsoluteURL(system)
                    || system.utf8.elementsEqual("urn:iso:std:iso:11073:10101".utf8) else {
                return false
            }
            for (field, value) in members {
                switch field {
                case "system", "code": continue
                case "display", "version":
                    guard Self.string.provedPrimitiveValue(value) else {
                        return false
                    }
                case "userSelected":
                    guard case .boolean = value else {
                        return false
                    }
                default: return false
                }
            }
            return true
        }

        mutating func proves(_ located: InheritedInvariantEvaluator.Located, kind: DeviceLiteralPlan.Kind) -> Bool {
            guard remaining > 0, !Task.isCancelled, located.indices.count == 1,
                  located.occurrence.representation == .object, located.occurrence.typeCode == "BackboneElement" else {
                return false
            }
            let key = Key(kind: kind, index: located.indices[0])
            if let cached = proofs[key] {
                return cached
            }
            let proved = proveObject(located.occurrence.members, kind: kind)
            proofs[key] = proved
            return proved
        }

        private mutating func charge(_ count: Int) -> Bool {
            Self.charge(count, remaining: &remaining)
        }

        private mutating func proveObject(_ object: [String: LosslessJSONValue], kind: DeviceLiteralPlan.Kind) -> Bool {
            // The generated authority admits only these literal children. Optional modifiers, extensions,
            // identifiers, references, unknown members and primitive companions defer the whole witness.
            guard object.count == 2, charge(object.count + 1), let type = object["type"] else {
                return false
            }
            switch kind {
            case .deviceName:
                guard let name = object["name"] else {
                    return false
                }
                return Self.string.provedPrimitiveValue(name) && Self.code.provedPrimitiveValue(type)
            case .version:
                guard let value = object["value"], Self.string.provedPrimitiveValue(value) else {
                    return false
                }
                return Self.proveConcept(type, remaining: &remaining)
            }
        }
    }
}

extension StructuralRuleEvaluator.EmptyEvidence {
    mutating func recordDeviceLiteral(
        _ plan: StructuralRuleEvaluator.DeviceLiteralPlan,
        paths: [AdmissionOccurrencePath],
        canonicalProfile: String,
        accounted: inout Set<Int>
    ) {
        for check in plan.checks {
            guard let canonicalRule = GeneratedProfileValidation.deviceLiteralRules[check.id], accounted.insert(check.id).inserted else {
                continue
            }
            let rule = ProfileRuleIdentity.bound(id: check.id, canonicalRule: canonicalRule, canonicalProfile: canonicalProfile)
            if check.invariant {
                for path in paths {
                    deviceInvariants.append(.init(rule: rule, occurrenceIndices: check.child ? path.indices + [0] : path.indices, passed: true))
                }
            } else if check.child {
                for path in paths {
                    findings.append(.init(rule: rule, passed: true, occurrenceCount: 1, parentIndices: path.indices, failedOccurrenceIndices: []))
                }
            } else {
                findings.append(.init(rule: rule, passed: true, occurrenceCount: paths.count, parentIndices: [], failedOccurrenceIndices: []))
            }
            mappedCount += 1
        }
    }
}
