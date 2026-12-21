//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime


/// Applies shared plans at each exact effective profile and physical source occurrence.
enum StaticObservationPresenceEvaluator {
    private typealias Generated = GeneratedStaticObservationPresenceInvariants
    private typealias Projection = StaticObservationPresenceProjection

    private struct OccurrenceOutcome {
        let indices: AdmissionOccurrencePath
        let passed: Bool
    }

    private enum RuleRead {
        case known([OccurrenceOutcome])
        case notApplicable
        case unresolved
    }

    static func evaluateAll(
        _ root: [String: LosslessJSONValue], profileIdentity: [String], remaining: inout Int
    ) -> InheritedInvariantEvaluator.Evaluation {
        var result = StaticMobileInvariantEvaluator.evaluate(root, profileIdentity: profileIdentity, remaining: &remaining)
        let presence = evaluate(root, profileIdentity: profileIdentity, remaining: &remaining)
        result.findings += presence.findings
        result.unresolved += presence.unresolved
        result.notApplicable += presence.notApplicable
        return result
    }

    /// The layout identity includes the complete physical projection and applicable rule family.
    static func application(for profileIdentity: [String]) -> (layout: Int, rules: [Int])? {
        guard GeneratedProfileValidation.coverageSHA256 == GeneratedStaticMobileObservationInvariants.coverageSHA256,
              profileIdentity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let index = Generated.profiles[profileIdentity], Generated.layouts.indices.contains(index) else {
            return nil
        }
        let layout = Generated.layouts[index]
        return (index, Generated.rules.filter { layout.mobile || $0.context == .rootAbsence }.map(\.id))
    }

    static func evaluate(
        _ root: [String: LosslessJSONValue], profileIdentity: [String], remaining: inout Int
    ) -> InheritedInvariantEvaluator.Evaluation {
        var evidence = InheritedInvariantEvaluator.Evaluation()
        guard let application = application(for: profileIdentity),
              let canonical = GeneratedProfileValidation.structuralProfiles[profileIdentity]?.canonicalIdentity else {
            return evidence
        }
        visit(root, layout: application.layout, remaining: &remaining, detailed: true) { rule, outcome in
            switch outcome {
            case .unresolved: evidence.unresolved.append(rule.id)
            case .notApplicable: evidence.notApplicable.append(rule.id)
            case .known(let outcomes):
                let identity = ProfileRuleIdentity.bound(id: rule.id, canonicalRule: rule.canonicalRule, canonicalProfile: canonical)
                for item in outcomes {
                    evidence.findings.append(.init(rule: identity, occurrenceIndices: item.indices.indices, passed: item.passed))
                }
            }
        }
        return evidence
    }

    static func collectFailures(
        _ root: [String: LosslessJSONValue], layouts: [Int], remaining: inout Int, into failures: inout [AdmissionFailure]
    ) {
        for layout in layouts {
            visit(root, layout: layout, remaining: &remaining, detailed: false) { rule, result in
                guard case .known(let outcomes) = result else {
                    return
                }
                for item in outcomes {
                    let location: String
                    switch rule.context {
                    case .rootAbsence: location = "Observation.dataAbsentReason"
                    case .rootResult: location = "Observation"
                    case .range: location = "Observation.referenceRange[\(item.indices[0])]"
                    case .low: location = "Observation.referenceRange[\(item.indices[0])].low.comparator"
                    case .high: location = "Observation.referenceRange[\(item.indices[0])].high.comparator"
                    }
                    failures.append(.init(ruleID: rule.id, location: location, kind: .presence))
                }
            }
        }
    }

    private static func visit(
        _ root: [String: LosslessJSONValue],
        layout index: Int,
        remaining: inout Int,
        detailed: Bool,
        record: (Generated.Rule, RuleRead) -> Void
    ) {
        guard Generated.layouts.indices.contains(index) else {
            return
        }
        let layout = Generated.layouts[index]
        for rule in Generated.rules where layout.mobile || rule.context == .rootAbsence {
            guard #available(iOS 18, macOS 15, watchOS 11, *),
                  root["resourceType"]?.string?.utf8.elementsEqual("Observation".utf8) == true,
                  !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
                  let result = try? evaluate(rule, root: root, layout: layout, remaining: &remaining, detailed: detailed) else {
                record(rule, .unresolved)
                continue
            }
            record(rule, result)
        }
    }

    @available(iOS 18, macOS 15, watchOS 11, *)
    private static func evaluate(
        _ rule: Generated.Rule,
        root: [String: LosslessJSONValue],
        layout: Generated.Layout,
        remaining: inout Int,
        detailed: Bool
    ) throws -> RuleRead {
        try Task.checkCancellation()
        let focuses: [Projection.Focus]
        switch rule.context {
        case .rootAbsence, .rootResult:
            focuses = [try Projection.root(root, layout: layout, includeComponents: rule.context == .rootResult, remaining: &remaining)]
        case .range:
            focuses = try Projection.ranges(root, quantityMember: nil, remaining: &remaining)
        case .low:
            focuses = try Projection.ranges(root, quantityMember: Generated.lowMember, remaining: &remaining)
        case .high:
            focuses = try Projection.ranges(root, quantityMember: Generated.highMember, remaining: &remaining)
        }
        guard !focuses.isEmpty else {
            return .notApplicable
        }
        let plan = Generated.plans[rule.plan]
        // Publish nothing until the whole rule's occurrence evaluation has succeeded.
        var results: [OccurrenceOutcome] = []
        for focus in focuses {
            guard remaining > 0 else {
                throw FHIRPathEvaluationError.unsupported("Presence invariant budget exhausted")
            }
            remaining -= 1
            let passed = try StaticInvariantPlans.evaluate(focus.node, base64: plan.base64, sha256: plan.sha256)
            if detailed || !passed { results.append(.init(indices: focus.indices, passed: passed)) }
        }
        return .known(results)
    }
}


extension InheritedInvariantEvaluator.Evaluation {
    var mappedRuleCount: Int {
        Set(findings.map { $0.rule.id } + unresolved + notApplicable).count
    }
}
