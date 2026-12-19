//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// The generated traversals have at most four occurrence levels and a 4,096 occurrence budget.
/// Keep their source positions inline; materialize indices only for detailed evidence or failures.
struct AdmissionOccurrencePath {
    private var packed: UInt64 = 0
    private(set) var count = 0

    var indices: [Int] { (0..<count).map { self[$0] } }

    func appending(_ index: Int) -> Self? {
        guard count < 4, (0..<4096).contains(index) else {
            return nil
        }
        var result = self
        result.packed |= UInt64(index) << (count * 12)
        result.count += 1
        return result
    }

    subscript(position: Int) -> Int {
        Int((packed >> (position * 12)) & 0xfff)
    }
}

enum AdmissionPredicateOutcome {
    case passed, failed, notApplicable, unresolved
}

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

struct AdmissionFailure: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case structural, inherited, binding, staticInvariant, presence
    }

    let ruleID: Int
    let location: String
    let kind: Kind
}

struct AdmissionSummary {
    var failures: [AdmissionFailure] = []
    // Each selected snapshot still has an explicit unresolved remainder and reference prerequisites.
    var complete: Bool { false }

    // These are the exact existing diagnostic identities for overlapping predicates.
    // swiftlint:disable:next cyclomatic_complexity
    func diagnostics(after existing: [ProducerDiagnostic]) -> [ProducerDiagnostic] {
        var result: [ProducerDiagnostic] = []
        for failure in failures {
            let code: String
            let existingCode: String?
            switch (failure.kind, failure.location) {
            case (.staticInvariant, "Observation.code"):
                code = "grove-mobile-code-system-1"
                existingCode = code
            case (.staticInvariant, "Observation.bodySite"):
                code = "grove-mobile-body-site-1"
                existingCode = code
            case (.staticInvariant, "Observation.method"):
                code = "grove-mobile-method-1"
                existingCode = code
            case (.staticInvariant, "Observation.component"):
                code = "obs-7"
                existingCode = code
            case (.presence, "Observation.dataAbsentReason"):
                code = "obs-6"
                existingCode = code
            case (.presence, "Observation"):
                code = "grove-mobile-result-1"
                existingCode = code
            case (.presence, _):
                code = failure.location.hasSuffix(".comparator") ? "sqty-1" : "obs-3"
                existingCode = code
            case (.structural, "Observation.issued"):
                code = "profile.generated-structural"
                existingCode = "profile.adapter-issued"
            case (.binding, "Observation.status"):
                code = "profile.generated-binding"
                existingCode = "profile.status-binding"
            case (.binding, "Observation.dataAbsentReason"):
                code = "profile.generated-binding"
                existingCode = "profile.data-absent-reason-binding"
            default:
                code = "profile.generated-" + failure.kind.rawValue
                existingCode = nil
            }
            if let existingCode, existing.contains(where: {
                $0.code == existingCode && ($0.location == failure.location || existingCode == "obs-7")
            }) {
                continue
            }
            let finding = WearableProfileValidator.diagnostic(
                code, failure.location, "The exact pinned profile rule \(failure.ruleID) failed"
            )
            result.append(finding)
        }
        return result
    }
}

/// Reuses the generated wire checks for definitive rejection of the recognized heart-rate closure.
enum HeartRateAdmission {
    struct SourceTypeSelection: Equatable, Sendable {
        let identity: [String]
        let url: String
        let fieldIndex: Int
        let ruleID: Int
    }

    struct OpaqueField: Equatable, Sendable {
        let field: Int
        let rules: [Int]
    }

    struct Application: Sendable {
        let identity: [String]
        let effectiveCount: Int
        let typed: [Int]
        let structural: [Int]
        let nested: [Int]
        let inherited: [Int]
        let binding: [Int]
        let opaque: [Int]
        let presence: [Int]
        let staticInvariant: [Int]
        let unresolved: [Int]
        let typedFallback: [Int]
        let sourceTypes: [SourceTypeSelection]
        let choiceApplicability: [Int]
        let identifierSliceBindings: [Int]
        let opaqueFields: [OpaqueField]
        let typedPresenceOverlap: [Int]
    }

    struct Plan: Sendable {
        let direct: [Int]
        let nested: StructuralRuleEvaluator.NestedSelection
        let inherited: [Int]
        let opaqueFields: [Int: [Int]]
        let presenceLayouts: [Int]
        let bindings: [Int]
        let sourceTypePlans: [Int]
        let staticIdentity: [String]
        let explicitClaims: [String]
        let typedFallback: Set<Int>
    }

    private static let plans = (
        mobile: makePlan(adapter: .mobile), healthKit: makePlan(adapter: .healthKit), withings: makePlan(adapter: .withings)
    )

    private static func explicitClaims(_ adapter: ScalarObservationProfileValidation.Adapter) -> [String] {
        let facts = GeneratedProfileValidation.heartRate
        switch adapter {
        case .mobile: return [facts.mobileProfile]
        case .healthKit: return [facts.mobileProfile, facts.healthKitProfile]
        case .withings: return [facts.mobileProfile, facts.withingsProfile]
        }
    }

    private static func selectedCanonicals(_ adapter: ScalarObservationProfileValidation.Adapter) -> [String] {
        let facts = GeneratedProfileValidation.heartRate
        let claims = explicitClaims(adapter)
        return [facts.mobileProfile] + facts.imposedProfiles + facts.inheritedProfiles + claims.dropFirst()
    }

    // Compose all exact selected profile applications once, including the separate sidecar mappings.
    // swiftlint:disable:next function_body_length
    static func makePlan(
        adapter: ScalarObservationProfileValidation.Adapter,
        applications: [Application] = GeneratedProfileValidation.heartRateAdmissionApplications,
        inventoryCoverage: String = GeneratedProfileValidation.heartRateAdmissionCoverageSHA256,
        staticCoverage: String = GeneratedStaticMobileObservationInvariants.coverageSHA256
    ) -> Plan? {
        guard inventoryCoverage == GeneratedProfileValidation.coverageSHA256,
              staticCoverage == inventoryCoverage, GeneratedOpaqueIdentifierPlans.coverage == inventoryCoverage else {
            return nil
        }
        var direct: [Int] = []
        var nested: [StructuralRuleEvaluator.NestedProfile] = []
        var inherited: [Int] = []
        var opaqueFields: [Int: [Int]] = [:]
        var presenceLayouts: [Int] = []
        var bindings: [Int] = []
        var sourceTypePlans: [Int] = []
        var staticIdentity: [String] = []
        var fallback: Set<Int> = []
        for canonical in selectedCanonicals(adapter) {
            let candidates = applications.filter { $0.identity.count == 3 && $0.identity[1].utf8.elementsEqual(canonical.utf8) }
            guard candidates.count == 1, let application = candidates.first, validate(application) else {
                return nil
            }
            let identity = application.identity
            guard let definition = GeneratedProfileValidation.structuralProfiles[identity],
                  let nestedDefinition = GeneratedProfileValidation.nestedStructuralProfiles[identity],
                  let inheritedDefinition = GeneratedProfileValidation.inheritedInvariantProfiles[identity],
                  let bindingIndex = GeneratedProfileValidation.requiredBindingProfiles[identity],
                  let presence = StaticObservationPresenceEvaluator.application(for: identity) else {
                      return nil
                  }
            direct += definition.fields
            nested.append(nestedDefinition)
            inherited += inheritedDefinition.fields
            for field in application.opaqueFields { opaqueFields[field.field, default: []] += field.rules }
            presenceLayouts.append(presence.layout)
            bindings += GeneratedProfileValidation.requiredBindingProfileShapes[bindingIndex].fields
            sourceTypePlans += GeneratedProfileValidation.requiredBindingSourceTypeHosts[identity]?.plans ?? []
            fallback.formUnion(application.typedFallback)
            if !application.staticInvariant.isEmpty {
                guard staticIdentity.isEmpty, identity == GeneratedStaticMobileObservationInvariants.profile else {
                    return nil
                }
                staticIdentity = identity
            }
        }
        guard !staticIdentity.isEmpty else {
            return nil
        }
        return .init(
            direct: unique(direct),
            nested: StructuralRuleEvaluator.nestedSelection(nested),
            inherited: unique(inherited),
            opaqueFields: opaqueFields.mapValues(unique),
            presenceLayouts: unique(presenceLayouts),
            bindings: unique(bindings),
            sourceTypePlans: unique(sourceTypePlans),
            staticIdentity: staticIdentity,
            explicitClaims: explicitClaims(adapter),
            typedFallback: fallback
        )
    }

    // A shared field descriptor has exactly the same generated traversal and predicates.
    // Different descriptors remain independent even if a snapshot rule ID is shared.
    private static func unique(_ fields: [Int]) -> [Int] {
        var seen: Set<Int> = []
        return fields.filter { seen.insert($0).inserted }
    }
}

extension HeartRateAdmission {
    // Keep the exact disjoint ownership comparison together so no validation family can silently disappear.
    // swiftlint:disable:next function_body_length
    private static func validate(_ application: Application) -> Bool {
        let identity = application.identity
        guard identity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
              let structural = GeneratedProfileValidation.structuralProfiles[identity], structural.resourceType == "Observation",
              let nested = GeneratedProfileValidation.nestedStructuralProfiles[identity],
              let inherited = GeneratedProfileValidation.inheritedInvariantProfiles[identity],
              let bindingIndex = GeneratedProfileValidation.requiredBindingProfiles[identity],
              let typed = GeneratedProfileValidation.heartRateRuleMappings.first(where: { $0.identity == identity }),
              structural.fields.allSatisfy(GeneratedProfileValidation.structuralFields.indices.contains),
              nested.fields.allSatisfy(GeneratedProfileValidation.nestedStructuralFields.indices.contains),
              inherited.fields.allSatisfy(GeneratedProfileValidation.inheritedInvariantFields.indices.contains),
              GeneratedProfileValidation.requiredBindingProfileShapes.indices.contains(bindingIndex),
              application.effectiveCount == inherited.effectiveRuleCount else {
                  return false
              }
        guard validIdentifierSlices(nested, expected: application.identifierSliceBindings) else {
            return false
        }
        let binding = GeneratedProfileValidation.requiredBindingProfileShapes[bindingIndex]
        guard binding.resourceType == "Observation",
              binding.fields.allSatisfy(GeneratedProfileValidation.requiredBindingFields.indices.contains) else {
            return false
        }
        let typedIDs = typed.rules.values.map(\.id)
        let directIDs = structural.fields.flatMap { GeneratedProfileValidation.structuralFields[$0].checks.map(\.id) }
        let nestedIDs = nested.fields.flatMap { GeneratedProfileValidation.nestedStructuralFields[$0].checks.map(\.id) }
        let inheritedIDs = inherited.fields.flatMap { GeneratedProfileValidation.inheritedInvariantFields[$0].checks.map(\.id) }
        let bindingIDs = binding.fields.map { GeneratedProfileValidation.requiredBindingFields[$0].ruleID }
        let staticIDs = identity == GeneratedStaticMobileObservationInvariants.profile
            ? GeneratedStaticMobileObservationInvariants.rules.map(\.id) : []
        guard let sourceTypes = sourceTypeSelections(for: identity),
              let presence = StaticObservationPresenceEvaluator.application(for: identity),
              validOpaque(application, canonical: structural.canonicalIdentity, fields: inherited.fields) else {
            return false
        }
        let choice = GeneratedProfileValidation.requiredBindingUCUMApplicability[identity].map { [$0.ruleID] } ?? []
        let fallback = Set(application.typedFallback)
        let presenceOverlap = Set(application.typedPresenceOverlap)
        let expectedPresenceOverlap = Set([typed.rules[.obs6]?.id, typed.rules[.mobileResult]?.id].compactMap { $0 })
        let all = application.typed + application.structural + application.nested + application.inherited + application.binding
            + application.staticInvariant + application.opaque + application.presence + application.unresolved
        return all.count == application.effectiveCount && Set(all).count == all.count
            && Set(directIDs).count == directIDs.count && Set(bindingIDs).count == bindingIDs.count
            && application.typedFallback.count == fallback.count
            && application.typed.sorted() == typedIDs.filter { !presenceOverlap.contains($0) }.sorted()
            && presenceOverlap == Set(typedIDs).intersection(presence.rules)
            && presenceOverlap == expectedPresenceOverlap
            && application.typedPresenceOverlap.count == presenceOverlap.count
            && application.presence.sorted() == presence.rules.sorted()
            && fallback == Set(directIDs + bindingIDs).intersection(typedIDs)
            && fallback == Set([typed.rules[.statusMinimum]?.id, typed.rules[.statusMaximum]?.id, typed.rules[.statusBinding]?.id].compactMap { $0 })
            && application.structural.sorted() == directIDs.filter { !fallback.contains($0) }.sorted()
            && application.nested.sorted() == nestedIDs.sorted()
            && application.inherited.sorted() == inheritedIDs.sorted()
            && application.binding.sorted() == bindingIDs.filter { !fallback.contains($0) }.sorted()
            && application.staticInvariant.sorted() == staticIDs.sorted()
            && application.sourceTypes.sorted { $0.ruleID < $1.ruleID } == sourceTypes.sorted { $0.ruleID < $1.ruleID }
            && application.choiceApplicability.sorted() == choice.sorted()
            && Set(choice).isSubset(of: application.unresolved)
    }

    private static func validOpaque(_ application: Application, canonical: String, fields: [Int]) -> Bool {
        let actual = OpaqueIdentifierInvariant.fields(for: canonical)
        let expected = application.opaqueFields
        guard Set(expected.map(\.field)).count == expected.count, expected.count == actual.count,
              application.opaque.sorted() == expected.flatMap(\.rules).sorted() else {
            return false
        }
        return expected.allSatisfy { field in
            fields.contains(field.field) && actual[field.field]?.sorted() == field.rules.sorted()
                && field.rules.allSatisfy { GeneratedOpaqueIdentifierPlans.rules[$0] != nil }
        }
    }

    private static func validIdentifierSlices(_ nested: StructuralRuleEvaluator.NestedProfile, expected: [Int]) -> Bool {
        let bindings = nested.identifierSliceBindings
        guard bindings == expected, Set(bindings).count == bindings.count,
              bindings.allSatisfy({ GeneratedProfileValidation.requiredBindingFields.indices.contains($0)
                  && GeneratedProfileValidation.requiredBindingFields[$0].identifierSlice != nil }) else {
            return false
        }
        return nested.fields.allSatisfy { index in
            guard let slice = GeneratedProfileValidation.nestedStructuralFields[index].identifierSliceBindingField else {
                return true
            }
            return bindings.contains(slice)
        }
    }

    // nil is a malformed host mapping; an empty collection is a proved absence of host selections.
    // swiftlint:disable:next discouraged_optional_collection
    private static func sourceTypeSelections(for hostIdentity: [String]) -> [SourceTypeSelection]? {
        guard let host = GeneratedProfileValidation.requiredBindingSourceTypeHosts[hostIdentity] else {
            return []
        }
        guard host.resourceType == "Observation", Set(host.plans).count == host.plans.count else {
            return nil
        }
        var selections: [SourceTypeSelection] = []
        for index in host.plans {
            guard GeneratedProfileValidation.requiredBindingSourceTypePlans.indices.contains(index) else {
                return nil
            }
            let plan = GeneratedProfileValidation.requiredBindingSourceTypePlans[index]
            guard plan.identity.count == 3, plan.url.utf8.elementsEqual(plan.identity[1].utf8),
                  plan.identity.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }),
                  GeneratedProfileValidation.requiredBindingFields.indices.contains(plan.fieldIndex),
                  GeneratedProfileValidation.requiredBindingFields[plan.fieldIndex].sourceTypeExtensionChoice != nil else {
                return nil
            }
            selections.append(.init(
                identity: plan.identity,
                url: plan.url,
                fieldIndex: plan.fieldIndex,
                ruleID: GeneratedProfileValidation.requiredBindingFields[plan.fieldIndex].ruleID
            ))
        }
        return selections
    }

    static func evaluate(
        written: LosslessJSONValue, adapter: ScalarObservationProfileValidation.Adapter, typed: TypedHeartRateChecks?, remaining: inout Int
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
        var failures: [AdmissionFailure] = []
        let skipping = typed?.statusEstablished == true ? plan.typedFallback : []
        StructuralRuleEvaluator.collectFailures(
            root, fields: (plan.direct, plan.nested), skipping: skipping, remaining: &remaining, into: &failures
        )
        InheritedInvariantEvaluator.collectFailures(root, fields: plan.inherited, opaque: plan.opaqueFields, remaining: &remaining, into: &failures)
        StaticMobileInvariantEvaluator.collectFailures(root, profileIdentity: plan.staticIdentity, remaining: &remaining, into: &failures)
        StaticObservationPresenceEvaluator.collectFailures(root, layouts: plan.presenceLayouts, remaining: &remaining, into: &failures)
        RequiredBindingEvaluator.collectFailures(root, fields: plan.bindings, skipping: skipping, remaining: &remaining, into: &failures)
        RequiredBindingEvaluator.collectSourceTypeFailures(root, plans: plan.sourceTypePlans, remaining: &remaining, into: &failures)
        guard !Task.isCancelled, !failures.isEmpty else {
            return .init()
        }
        var seen: Set<AdmissionFailure> = []
        return .init(failures: failures.filter { seen.insert($0).inserted })
    }
}
