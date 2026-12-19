//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime
import Foundation
import Synchronization


/// Executes exact, generated root invariants over proved observation projections.
enum StaticMobileInvariantEvaluator {
    private static let coding = InheritedInvariantEvaluator.Arm(
        name: "coding", repeating: true, wireKind: .object, representation: .object, typeCode: "Coding", shape: nil
    )
    private static let system = InheritedInvariantEvaluator.Arm(
        name: "system", repeating: false, wireKind: .string, representation: .primitive, typeCode: "uri", shape: nil
    )

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static let plans = Mutex<[Int: FHIRPathExpressionPlan]>([:])

    static func evaluate(
        _ root: [String: LosslessJSONValue], profileIdentity: [String], remaining: inout Int
    ) -> InheritedInvariantEvaluator.Evaluation {
        var evidence = InheritedInvariantEvaluator.Evaluation()
        guard profileIdentity.elementsEqual(GeneratedStaticMobileObservationInvariants.profile, by: { $0.utf8.elementsEqual($1.utf8) }),
              GeneratedProfileValidation.coverageSHA256 == GeneratedStaticMobileObservationInvariants.coverageSHA256 else {
            return evidence
        }
        for rule in GeneratedStaticMobileObservationInvariants.rules {
            guard #available(iOS 18, macOS 15, watchOS 11, *),
                  root["resourceType"]?.string?.utf8.elementsEqual("Observation".utf8) == true,
                  root["modifierExtension"] == nil, root["implicitRules"] == nil,
                  let passed = try? evaluate(rule, root: root, remaining: &remaining) else {
                evidence.unresolved.append(rule.id)
                continue
            }
            let identity = ProfileRuleIdentity.bound(
                id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: GeneratedStaticMobileObservationInvariants.canonicalProfile
            )
            evidence.findings.append(.init(rule: identity, occurrenceIndices: [], passed: passed))
        }
        return evidence
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func plan(_ rule: GeneratedStaticMobileObservationInvariants.Rule) throws -> FHIRPathExpressionPlan {
        try plans.withLock { cache in
            if let cached = cache[rule.id] {
                return cached
            }
            guard let data = Data(base64Encoded: rule.planBase64, options: .ignoreUnknownCharacters) else {
                throw FHIRPathEvaluationError.malformedExpression("Invalid generated invariant plan")
            }
            let plan = try FHIRPathExpressionPlan.decodeVerified(
                data, expectedSHA256: rule.planSHA256, allowedConstants: rule.field == "component" ? ["resource"] : []
            )
            cache[rule.id] = plan
            return plan
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func evaluate(
        _ rule: GeneratedStaticMobileObservationInvariants.Rule, root: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> Bool {
        try Task.checkCancellation()
        let projected = rule.field == "component"
            ? try StaticMobileComponentCodeProjection.project(root, remaining: &remaining)
            : project(rule.field, root: root, remaining: &remaining)
        guard let projected,
              let utc = TimeZone(secondsFromGMT: 0) else {
            throw FHIRPathEvaluationError.unsupported("Unproved invariant projection")
        }
        // The only environment constant is the original root of the obs-7 projection.
        let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 0), timeZone: utc)
        let focus = FHIRPathValue.object(projected)
        let context = FHIRPathEvaluationContext(
            focus: [focus], constants: rule.field == "component" ? ["resource": [focus]] : [:], clock: clock
        )
        let results = try plan(rule).evaluate(context: context)
        try Task.checkCancellation()
        guard case .boolean(let passed)? = results.first, results.count == 1 else {
            throw FHIRPathEvaluationError.unsupported("Non-boolean invariant result")
        }
        return passed
    }

    private static func project(
        _ field: String, root: [String: LosslessJSONValue], remaining: inout Int
    ) -> FHIRPathNode? {
        let member = InheritedInvariantEvaluator.Arm(
            name: field, repeating: false, wireKind: .object, representation: .object, typeCode: "CodeableConcept", shape: nil
        )
        guard case .known(let concepts) = member.read(root, remaining: &remaining, allowEmptyObject: false) else {
            return nil
        }
        guard let value = concepts.first else {
            return .object([:])
        }
        guard value.members["implicitRules"] == nil,
              case .known(let codings) = coding.read(value.members, remaining: &remaining, allowEmptyObject: false) else {
            return nil
        }
        var nodes: [FHIRPathNode] = []
        for occurrence in codings {
            guard occurrence.members["implicitRules"] == nil,
                  let node = projectSystem(occurrence.members, remaining: &remaining) else {
                return nil
            }
            nodes.append(node)
        }
        return .object([field: .object(["coding": .array(nodes)])])
    }

    private static func projectSystem(_ members: [String: LosslessJSONValue], remaining: inout Int) -> FHIRPathNode? {
        // The signed primitive reader proves a plain HTTP(S) URI and its companion. The exact
        // IEEE system also has a fixed, valid URN spelling. Other URI shapes remain unresolved.
        if members["system"]?.string?.utf8.elementsEqual("urn:iso:std:iso:11073:10101".utf8) == true, members["_system"] == nil {
            guard remaining > 0 else {
                return nil
            }
            remaining -= 1
            return .object(["system": .string("urn:iso:std:iso:11073:10101")])
        }
        guard case .known(let values) = system.read(members, remaining: &remaining, allowEmptyObject: false) else {
            return nil
        }
        guard let occurrence = values.first else {
            return .object([:])
        }
        guard occurrence.hasValue, let text = members["system"]?.string else {
            return nil
        }
        return .object(["system": .string(text)])
    }
}
