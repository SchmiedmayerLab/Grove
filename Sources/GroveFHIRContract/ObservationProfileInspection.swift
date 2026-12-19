//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
import ModelsR4

/// Rejection evidence for exact Observation claims. Full profile and reference proof remains with official validation.
package enum ObservationProfileInspection {
    struct Selection: Sendable {
        let identity: [String]
        let selectable: Bool
        let imposed: [[String]]
        let inherited: [[String]]
    }

    package struct Evidence: Sendable {
        package let direct: [[String]]
        package let imposed: [[String]]
        package let inherited: [[String]]
        package let result: ProfileValidationResult
    }

    private struct Prepared: Sendable {
        let selections: [String: Selection]
        let plans: ModePlans
    }

    // Only the finite, already verified catalog modes reach this cache. NSLock is available
    // on the lowered deployment targets as well as the ordinary Swift package targets.
    private final class ModePlans: Sendable {
        private let applications: [[String]: ProfileAdmissionEvaluator.Application]
        private let coverage: String
        private let lock = NSLock()
        nonisolated(unsafe) private var plans: [[[String]]: ProfileAdmissionEvaluator.Plan] = [:]

        init(applications: [ProfileAdmissionEvaluator.Application], coverage: String) {
            self.applications = Dictionary(uniqueKeysWithValues: applications.map { ($0.identity, $0) })
            self.coverage = coverage
        }

        func plan(direct: [[String]], imposed: [[String]]) throws -> ProfileAdmissionEvaluator.Plan? {
            let key = direct.sorted { $0.lexicographicallyPrecedes($1) }
            try _Concurrency.Task<Never, Never>.checkCancellation()
            let plan: ProfileAdmissionEvaluator.Plan? = try lock.withLock {
                try _Concurrency.Task<Never, Never>.checkCancellation()
                if let cached = plans[key] {
                    return cached
                }
                let identities = key + imposed
                let rows = identities.compactMap { applications[$0] }
                guard rows.count == identities.count,
                      let combined = ProfileAdmissionEvaluator.makePlan(
                          applications: rows, resourceType: "Observation", inventoryCoverage: coverage
                      ) else {
                    return nil
                }
                plans[key] = combined
                return combined
            }
            try _Concurrency.Task<Never, Never>.checkCancellation()
            return plan
        }
    }

    private static let generated = prepare()

    // Use the same catalog-derived semantic/adapter memberships as ExchangeGraph.
    static var catalogCanonicals: Set<String> {
        Set(ExchangeGraph.canonicalStrings(
            ProfileClaims.singleObservationProfiles + ProfileClaims.sharedObservationProfiles
                + ProfileClaims.observationAdapterProfiles + ProfileClaims.exactObservationProfileModes.flatMap { $0 }
        ))
    }

    private static func validIdentity(_ identity: [String]) -> Bool {
        identity.count == 3 && identity.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { $0 < 128 } }
    }

    private static func prepare() -> Prepared? {
        let rows = GeneratedProfileValidation.observationAdmissionSelections
        let applications = GeneratedProfileValidation.observationAdmissionApplications
        let coverage = GeneratedProfileValidation.observationAdmissionCoverageSHA256
        guard coverage == GeneratedProfileValidation.coverageSHA256,
              rows.count == 250, rows.allSatisfy({ validIdentity($0.identity) }),
              Set(rows.map { $0.identity[1] }).count == rows.count else {
            return nil
        }
        let known = Set(rows.map { $0.identity[1] })
        let measurements = Set(ExchangeGraph.canonicalStrings(MeasurementCatalog.all.map(\.profile)))
        let selected = rows.filter(\.selectable)
        guard measurements.isSubset(of: catalogCanonicals),
              Set(selected.map { $0.identity[1] }) == known.intersection(catalogCanonicals),
              selected.count == 248,
              rows.allSatisfy({ validSelection($0) }),
              Set(applications.map(\.identity)) == Set(selected.flatMap { [$0.identity] + $0.imposed }),
              ProfileAdmissionEvaluator.makePlans(
                  applications: applications, resourceType: "Observation", inventoryCoverage: coverage
              ) != nil else {
            return nil
        }
        return Prepared(
            selections: Dictionary(uniqueKeysWithValues: rows.map { ($0.identity[1], $0) }),
            plans: ModePlans(applications: applications, coverage: coverage)
        )
    }

    private static func validSelection(_ row: Selection) -> Bool {
        let imposed = Set(row.imposed)
        let inherited = Set(row.inherited)
        return (row.imposed + row.inherited).allSatisfy(validIdentity)
            && imposed.count == row.imposed.count && inherited.count == row.inherited.count
            && imposed.isDisjoint(with: inherited) && !imposed.contains(row.identity) && !inherited.contains(row.identity)
    }

    /// This entry point is intentionally separate from wearable admission and never returns a valid result.
    package static func inspect(_ bytes: Data) throws -> Evidence {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let written: LosslessJSONValue
        do {
            try StrictJSONDocument.validate(bytes, rejectCanonicalAliases: true)
            written = try LosslessJSONValue(parsing: bytes)
        } catch let error as StrictJSONScanner.ScanError where error == .nestingLimit || error == .nonFiniteNumber {
            return pending("profile.json-limit")
        } catch {
            return pending("profile.observation-json")
        }
        guard let root = written.object, root["resourceType"]?.string == "Observation",
              root["_resourceType"] == nil, root["_meta"] == nil,
              modifierContextIsKnown(written) else {
            return pending("profile.unsupported-resource")
        }
        guard let generated else {
            return pending("profile.coverage-unavailable")
        }
        let direct = selected(root, bytes: bytes, prepared: generated)
        guard !direct.isEmpty else {
            return pending("profile.unsupported-claim")
        }
        return try evaluate(root, direct: direct, prepared: generated)
    }

    // Refuse modifiers even in component or extension subtrees before deriving negative findings.
    private static func modifierContextIsKnown(_ written: LosslessJSONValue) -> Bool {
        var remaining = 4096
        return modifierContextIsKnown(written, remaining: &remaining)
    }

    private static func modifierContextIsKnown(_ written: LosslessJSONValue, remaining: inout Int) -> Bool {
        guard remaining > 0 else {
            return false
        }
        remaining -= 1
        if let object = written.object {
            return !StructuralRuleEvaluator.hasUnprovedModifierContext(object)
                && object.values.allSatisfy { modifierContextIsKnown($0, remaining: &remaining) }
        }
        if let array = written.array {
            return array.allSatisfy { modifierContextIsKnown($0, remaining: &remaining) }
        }
        return true
    }

    private static func selected(_ root: [String: LosslessJSONValue], bytes: Data, prepared: Prepared) -> [Selection] {
        let claims = BundleWrittenEntryChecks.claims(in: root)
        guard !claims.isEmpty, claims.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let observation = try? JSONDecoder().decode(Observation.self, from: bytes),
              ExchangeGraph.canonicalStrings(observation.meta?.profile ?? []) == claims else {
            return []
        }
        do {
            try ExchangeGraph.validateObservationProfileClaim(observation)
        } catch {
            return []
        }
        let rows = claims.compactMap { prepared.selections[$0] }
        guard rows.count == claims.count, rows.allSatisfy(\.selectable) else {
            return []
        }
        return rows
    }

    private static func evaluate(
        _ root: [String: LosslessJSONValue], direct: [Selection], prepared: Prepared
    ) throws -> Evidence {
        let identities = direct.map(\.identity)
        let imposed = Set(direct.flatMap(\.imposed)).subtracting(identities).sorted { $0.lexicographicallyPrecedes($1) }
        let inherited = Set(direct.flatMap(\.inherited)).sorted { $0.lexicographicallyPrecedes($1) }
        guard let plan = try prepared.plans.plan(direct: identities, imposed: imposed) else {
            return pending("profile.coverage-unavailable")
        }
        var remaining = 4096
        let summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(
            root, plan: plan, skipping: [], remaining: &remaining
        )
        let findings = summary.diagnostics(after: [])
        try _Concurrency.Task<Never, Never>.checkCancellation()
        var seen: Set<ProducerDiagnostic> = []
        return Evidence(direct: identities, imposed: imposed, inherited: inherited, result: .init(
            errors: findings.filter { seen.insert($0).inserted },
            unresolved: [diagnostic(remaining > 0 ? "profile.graph-coverage" : "profile.occurrence-budget")]
        ))
    }

    private static func pending(_ code: String) -> Evidence {
        Evidence(direct: [], imposed: [], inherited: [], result: .init(errors: [], unresolved: [diagnostic(code)]))
    }

    private static func diagnostic(_ code: String) -> ProducerDiagnostic {
        .init(code: code, reason: "Exact Observation profile proof remains incomplete", location: "Observation")
    }
}
