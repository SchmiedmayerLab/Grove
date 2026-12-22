//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime


/// Executes exact, generated root invariants over proved observation projections.
enum StaticMobileInvariantEvaluator {
    private static let coding = InheritedInvariantEvaluator.Arm(
        name: "coding", repeating: true, wireKind: .object, representation: .object, typeCode: "Coding", shape: nil
    )
    private static let system = InheritedInvariantEvaluator.Arm(
        name: "system", repeating: false, wireKind: .string, representation: .primitive, typeCode: "uri", shape: nil
    )

    private static let allRuleIDs = GeneratedStaticMobileObservationInvariants.rules.map(\.id)
    private static let sharedRuleIDs = GeneratedStaticMobileObservationInvariants.rules.filter { $0.field != "component" }.map(\.id)

    static func ruleIDs(for profile: [String]) -> [Int] {
        if profile.elementsEqual(GeneratedStaticMobileObservationInvariants.profile, by: { $0.utf8.elementsEqual($1.utf8) }) {
            return allRuleIDs
        }
        guard profile.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              GeneratedProfileValidation.sharedStaticMobileObservationProfiles.contains(profile) else {
            return []
        }
        return sharedRuleIDs
    }

    static func evaluate(
        _ root: [String: LosslessJSONValue], profileIdentity: [String], remaining: inout Int
    ) -> InheritedInvariantEvaluator.Evaluation {
        var evidence = InheritedInvariantEvaluator.Evaluation()
        guard profileIdentity.elementsEqual(GeneratedStaticMobileObservationInvariants.profile, by: { $0.utf8.elementsEqual($1.utf8) }) else {
            return evidence
        }
        visit(root, ruleIDs: allRuleIDs, remaining: &remaining) { rule, outcome in
            guard outcome == .passed || outcome == .failed else {
                evidence.unresolved.append(rule.id)
                return
            }
            let identity = ProfileRuleIdentity.bound(
                id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: GeneratedStaticMobileObservationInvariants.canonicalProfile
            )
            evidence.findings.append(.init(rule: identity, occurrenceIndices: [], passed: outcome == .passed))
        }
        return evidence
    }

    static func collectFailures(
        _ root: [String: LosslessJSONValue], ruleIDs: [Int], remaining: inout Int, into failures: inout [AdmissionFailure]
    ) {
        visit(root, ruleIDs: ruleIDs, remaining: &remaining) { rule, outcome in
            if outcome == .failed {
                failures.append(.init(ruleID: rule.id, location: "Observation." + rule.field, kind: .staticInvariant))
            }
        }
    }

    private static func visit(
        _ root: [String: LosslessJSONValue],
        ruleIDs: [Int],
        remaining: inout Int,
        record: (GeneratedStaticMobileObservationInvariants.Rule, AdmissionPredicateOutcome) -> Void
    ) {
        guard GeneratedProfileValidation.coverageSHA256 == GeneratedStaticMobileObservationInvariants.coverageSHA256 else {
            return
        }
        for rule in GeneratedStaticMobileObservationInvariants.rules where ruleIDs.contains(rule.id) {
            guard #available(iOS 18, macOS 15, watchOS 11, *),
                  root["resourceType"]?.string?.utf8.elementsEqual("Observation".utf8) == true,
                  !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
                record(rule, .unresolved)
                continue
            }
            if let passed = try? evaluate(rule, root: root, remaining: &remaining) {
                record(rule, passed ? .passed : .failed)
            } else {
                record(rule, .unresolved)
            }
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
        guard let projected else {
            throw FHIRPathEvaluationError.unsupported("Unproved invariant projection")
        }
        return try StaticInvariantPlans.evaluate(
            projected, base64: rule.planBase64, sha256: rule.planSHA256, allowResource: rule.field == "component"
        )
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
        guard !StructuralRuleEvaluator.hasUnprovedModifierContext(value.members),
              case .known(let codings) = coding.read(value.members, remaining: &remaining, allowEmptyObject: false) else {
            return nil
        }
        var nodes: [FHIRPathNode] = []
        for occurrence in codings {
            guard !StructuralRuleEvaluator.hasUnprovedModifierContext(occurrence.members),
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
