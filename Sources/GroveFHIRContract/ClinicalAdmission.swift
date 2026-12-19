//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

/// Additional independently proved predicates belonging to the unresolved remainder of an exact application.
struct ClinicalAdmissionRegistration: Sendable {
    let identity: ProfileSnapshotIdentity
    let payloadRule: Int?
    let containmentRules: [Int]
}

/// Builds the clinical graph inspector once from reviewed, exact generated source inputs.
/// An absent or inconsistent table leaves the ordinary fallback available.
enum ClinicalAdmission {
    private struct ModePlan {
        let common: ProfileAdmissionEvaluator.Plan
        let payloads: [[String]]
        let containment: [String]
    }

    static func inspection(
        modes: [DocumentProfileSelection],
        applications: [ProfileAdmissionEvaluator.Application],
        registrations: [ClinicalAdmissionRegistration],
        coverage: String
    ) -> ClinicalInspection? {
        guard let selector = DocumentProfileSelector(modes: modes, family: .clinical),
              coverage == GeneratedProfileValidation.coverageSHA256,
              Set(applications.map(\.identity)).count == applications.count,
              Set(registrations.map(\.identity)).count == registrations.count,
              registrations.filter({ $0.payloadRule != nil }).count == 2 else {
            return nil
        }
        let selected = Set(modes.flatMap(\.evaluationProfiles))
        guard Set(applications.map(\.identity)) == Set(selected.map(\.inventoryKey)),
              Set(registrations.map(\.identity)) == selected else {
            return nil
        }
        let byIdentity = Dictionary(uniqueKeysWithValues: applications.map { ($0.identity, $0) })
        let registered = Dictionary(uniqueKeysWithValues: registrations.map { ($0.identity, $0) })
        var plans: [DocumentProfileSelection: ModePlan] = [:]
        for mode in modes {
            guard let plan = makePlan(mode, applications: byIdentity, registrations: registered, coverage: coverage) else {
                return nil
            }
            plans[mode] = plan
        }
        return ClinicalInspection(select: selector.select, selectionFailures: { written, selection in
            try Task.checkCancellation()
            guard let plan = plans[selection], let root = written.object else {
                return []
            }
            var remaining = 4096
            var result = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(root, plan: plan.common, skipping: [], remaining: &remaining)
            for identity in plan.payloads {
                try ClinicalPayloadPresence.collectFailures(written, profileIdentity: identity, remaining: &remaining, into: &result.failures)
            }
            if !plan.containment.isEmpty {
                try StaticDomainContainmentEvaluator.collectFailures(
                    root, profileIdentity: plan.containment, remaining: &remaining, into: &result.failures
                )
            }
            try Task.checkCancellation()
            var seen: Set<AdmissionFailure> = []
            result.failures = result.failures.filter { seen.insert($0).inserted }
            return result.diagnostics(after: [])
        })
    }

    private static func makePlan(
        _ mode: DocumentProfileSelection,
        applications: [[String]: ProfileAdmissionEvaluator.Application],
        registrations: [ProfileSnapshotIdentity: ClinicalAdmissionRegistration],
        coverage: String
    ) -> ModePlan? {
        var rows: [ProfileAdmissionEvaluator.Application] = []
        var payloads: [[String]] = []
        var containment: [String] = []
        var containmentRules: [Int] = []
        for identity in mode.evaluationProfiles {
            let key = identity.inventoryKey
            guard let application = applications[key], let registration = registrations[identity] else {
                return nil
            }
            let extra = [registration.payloadRule].compactMap { $0 } + registration.containmentRules
            guard Set(extra).count == extra.count, Set(extra).isSubset(of: application.unresolved),
                  !registration.containmentRules.isEmpty,
                  ClinicalPayloadPresence.rule(for: key)?.id == registration.payloadRule,
                  StaticDomainContainmentEvaluator.ruleIDs(for: key) == registration.containmentRules else {
                return nil
            }
            if registration.payloadRule != nil {
                payloads.append(key)
            }
            // A single exact DomainResource plan serves these equivalent root occurrences.
            if containment.isEmpty {
                containment = key
                containmentRules = registration.containmentRules
            } else if containmentRules != registration.containmentRules {
                return nil
            }
            rows.append(application)
        }
        guard let common = ProfileAdmissionEvaluator.makePlan(
            applications: rows, resourceType: "DocumentReference", inventoryCoverage: coverage
        ) else {
            return nil
        }
        return .init(common: common, payloads: payloads, containment: containment)
    }
}
