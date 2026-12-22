//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// Applies independently generated containment plans at the selected DomainResource root.
enum StaticDomainContainmentEvaluator {
    private typealias Generated = GeneratedStaticDomainContainmentInvariants

    private static func selection(for profileIdentity: [String]) -> (String, [Generated.Rule])? {
        guard GeneratedProfileValidation.coverageSHA256 == Generated.coverageSHA256,
              profileIdentity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let type = Generated.profiles[profileIdentity],
              let rules = Generated.rulesByResourceType[type] else {
            return nil
        }
        return (type, rules)
    }

    static func ruleIDs(for profileIdentity: [String]) -> [Int] {
        selection(for: profileIdentity)?.1.map(\.id) ?? []
    }

    static func evaluate(
        _ root: [String: LosslessJSONValue], profileIdentity: [String], remaining: inout Int
    ) -> InheritedInvariantEvaluator.Evaluation {
        var result = InheritedInvariantEvaluator.Evaluation()
        guard let selected = selection(for: profileIdentity),
              let canonical = GeneratedProfileValidation.structuralProfiles[profileIdentity]?.canonicalIdentity else {
            return result
        }
        visit(root, selected: selected, remaining: &remaining) { rule, outcome in
            switch outcome {
            case .unresolved:
                result.unresolved.append(rule.id)
            case .passed, .failed:
                let identity = ProfileRuleIdentity.bound(id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: canonical)
                result.findings.append(.init(rule: identity, occurrenceIndices: [], passed: outcome == .passed))
            }
        }
        return result
    }

    static func collectFailures(
        _ root: [String: LosslessJSONValue], profileIdentity: [String], remaining: inout Int, into failures: inout [AdmissionFailure]
    ) throws {
        try Task.checkCancellation()
        appendFailures(root, profileIdentity: profileIdentity, remaining: &remaining, into: &failures)
        try Task.checkCancellation()
    }

    static func appendFailures(
        _ root: [String: LosslessJSONValue], profileIdentity: [String], remaining: inout Int, into failures: inout [AdmissionFailure]
    ) {
        guard !Task.isCancelled, let selected = selection(for: profileIdentity) else {
            return
        }
        visit(root, selected: selected, remaining: &remaining) { rule, outcome in
            if outcome == .failed {
                failures.append(.init(ruleID: rule.id, location: selected.0, kind: .inherited))
            }
        }
    }

    private static func visit(
        _ root: [String: LosslessJSONValue],
        selected: (String, [Generated.Rule]),
        remaining: inout Int,
        record: (Generated.Rule, AdmissionPredicateOutcome) -> Void
    ) {
        for rule in selected.1 {
            guard #available(iOS 18, macOS 15, watchOS 11, *),
                  root["resourceType"]?.string?.utf8.elementsEqual(selected.0.utf8) == true,
                  remaining > 0 else {
                record(rule, .unresolved)
                continue
            }
            remaining -= 1
            if let passed = try? evaluate(rule, root: root, remaining: &remaining) {
                record(rule, passed ? .passed : .failed)
            } else {
                record(rule, .unresolved)
            }
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func evaluate(
        _ rule: Generated.Rule, root: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> Bool {
        try Task.checkCancellation()
        let projected = try StaticDomainContainmentProjection.project(
            root, context: rule.context, resourceKinds: Generated.resourceKinds, remaining: &remaining
        )
        let plan = Generated.plans[rule.plan]
        return try StaticInvariantPlans.evaluate(projected, base64: plan.base64, sha256: plan.sha256)
    }
}
