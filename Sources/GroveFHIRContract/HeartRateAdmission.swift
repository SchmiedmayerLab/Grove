//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Fixed typed outcomes, available only after the existing model-preservation check.
struct TypedHeartRateChecks {
    private var known: UInt16 = 0
    private var passed: UInt16 = 0

    var statusEstablished: Bool { known & 0b111 == 0b111 }

    // One bit for each existing typed evidence check.
    // swiftlint:disable:next cyclomatic_complexity
    private static func bit(_ check: HeartRateRuleEvidence.Check) -> UInt16 {
        switch check {
        case .statusMinimum: 1 << 0
        case .statusMaximum: 1 << 1
        case .statusBinding: 1 << 2
        case .primaryPattern: 1 << 3
        case .sliceMinimum: 1 << 4
        case .sliceMaximum: 1 << 5
        case .sliceSystem: 1 << 6
        case .sliceCode: 1 << 7
        case .obs6: 1 << 8
        case .mobileResult: 1 << 9
        case .vs2: 1 << 10
        }
    }

    mutating func record(_ check: HeartRateRuleEvidence.Check, passed outcome: Bool) {
        let bit = Self.bit(check)
        known |= bit
        passed = outcome ? passed | bit : passed & ~bit
    }

    func outcome(_ check: HeartRateRuleEvidence.Check) -> AdmissionPredicateOutcome {
        let bit = Self.bit(check)
        return known & bit == 0 ? .unresolved : passed & bit != 0 ? .passed : .failed
    }
}

/// Selects only the recognized heart-rate closure and supplies its existing typed substitutions.
enum HeartRateAdmission {
    typealias Application = ProfileAdmissionEvaluator.Application
    typealias Plan = ProfileAdmissionEvaluator.Plan

    private static let plans = (
        mobile: makePlan(adapter: .mobile), healthKit: makePlan(adapter: .healthKit), withings: makePlan(adapter: .withings)
    )

    private static func explicitClaims(_ adapter: ScalarObservationProfile.Adapter) -> [String] {
        let facts = GeneratedProfileValidation.heartRate
        switch adapter {
        case .mobile: return [facts.mobileProfile]
        case .healthKit: return [facts.mobileProfile, facts.healthKitProfile]
        case .withings: return [facts.mobileProfile, facts.withingsProfile]
        }
    }

    private static func selectedCanonicals(_ adapter: ScalarObservationProfile.Adapter) -> [String] {
        let facts = GeneratedProfileValidation.heartRate
        let claims = explicitClaims(adapter)
        return [facts.mobileProfile] + facts.imposedProfiles + facts.inheritedProfiles + claims.dropFirst()
    }

    static func makePlan(
        adapter: ScalarObservationProfile.Adapter,
        applications: [Application] = GeneratedProfileValidation.heartRateAdmissionApplications,
        inventoryCoverage: String = GeneratedProfileValidation.heartRateAdmissionCoverageSHA256,
        staticCoverage: String = GeneratedStaticMobileObservationInvariants.coverageSHA256
    ) -> Plan? {
        var selected: [Application] = []
        var ownership: [[String]: ProfileAdmissionEvaluator.TypedOwnership] = [:]
        for canonical in selectedCanonicals(adapter) {
            let candidates = applications.filter { $0.identity.count == 3 && $0.identity[1].utf8.elementsEqual(canonical.utf8) }
            guard candidates.count == 1, let application = candidates.first,
                  let typed = GeneratedProfileValidation.heartRateRuleMappings.first(where: { $0.identity == application.identity }),
                  StaticObservationPresenceEvaluator.application(for: application.identity) != nil else {
                return nil
            }
            selected.append(application)
            ownership[application.identity] = .init(
                ruleIDs: typed.rules.values.map(\.id),
                statusFallback: Set([
                    typed.rules[.statusMinimum]?.id, typed.rules[.statusMaximum]?.id, typed.rules[.statusBinding]?.id
                ].compactMap { $0 }),
                presenceOverlap: Set([typed.rules[.obs6]?.id, typed.rules[.mobileResult]?.id].compactMap { $0 })
            )
        }
        guard let plan = ProfileAdmissionEvaluator.makePlan(
            applications: selected,
            resourceType: "Observation",
            inventoryCoverage: inventoryCoverage,
            staticCoverage: staticCoverage,
            typedOwnership: ownership,
            explicitClaims: explicitClaims(adapter)
        ), !plan.staticRuleIDs.isEmpty else {
            return nil
        }
        return plan
    }

    static func evaluate(
        written: LosslessJSONValue, adapter: ScalarObservationProfile.Adapter, typed: TypedHeartRateChecks?, remaining: inout Int
    ) -> AdmissionSummary {
        guard let root = written.object, root["resourceType"]?.string?.utf8.elementsEqual("Observation".utf8) == true,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
              let meta = root["meta"]?.object, meta["_profile"] == nil, meta["modifierExtension"] == nil,
              let claimed = meta["profile"]?.array, !Task.isCancelled else {
                  return .init()
              }
        let plan: Plan?
        switch adapter {
        case .mobile: plan = plans.mobile
        case .healthKit: plan = plans.healthKit
        case .withings: plan = plans.withings
        }
        guard let plan, claimed.count == plan.explicitClaims.count,
              plan.explicitClaims.allSatisfy({ expected in claimed.contains { $0.string?.utf8.elementsEqual(expected.utf8) == true } }) else {
            return .init()
        }
        let skipping = typed?.statusEstablished == true ? plan.typedFallback : []
        var summary = ProfileAdmissionEvaluator.evaluateCheckedRoot(root, plan: plan, skipping: skipping, remaining: &remaining)
        if root["contained"] != nil || root["_contained"] != nil, let identity = plan.identities.first {
            // All selected heart-rate profiles inherit the same generated DomainResource containment checks.
            StaticDomainContainmentEvaluator.appendFailures(
                root, profileIdentity: identity, remaining: &remaining, into: &summary.failures
            )
        }
        return summary
    }
}
