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

struct AdmissionFailure: Hashable, Sendable {
    enum Kind: String, Hashable, Sendable {
        case structural, inherited, binding, staticInvariant, presence, clinicalPayload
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
    // swiftlint:disable:next cyclomatic_complexity function_body_length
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
            case (.clinicalPayload, _):
                code = "clinical-record-payload-1"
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
            let finding = ProducerDiagnostic(
                code: code, reason: "The exact pinned profile rule \(failure.ruleID) failed", location: failure.location
            )
            result.append(finding)
        }
        return result
    }
}

/// Internal plan compiler and bounded rejection using the existing generated predicate loops.
/// It does not select profiles, establish native admission, or interpret unknown coverage.
enum ProfileAdmissionEvaluator {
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

    struct RuleDisposition: Equatable, Sendable {
        let annotations: [Int]
        let actorPolicy: [Int]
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
        /// Source annotations are recorded independently of validation outcomes.
        let annotations: [Int]
        /// Must Support obligations require purpose-specific producer/consumer evidence.
        let actorPolicy: [Int]
        let unresolved: [Int]
        let typedFallback: [Int]
        let sourceTypes: [SourceTypeSelection]
        let choiceApplicability: [Int]
        let identifierSliceBindings: [Int]
        let opaqueFields: [OpaqueField]
        let typedPresenceOverlap: [Int]
    }

    /// Typed substitutions are supplied only by the existing typed wearable owner.
    struct TypedOwnership: Sendable {
        var ruleIDs: [Int] = []
        var statusFallback: Set<Int> = []
        var presenceOverlap: Set<Int> = []
    }

    struct Plan: Sendable {
        let resourceType: String
        let identities: [[String]]
        let direct: [Int]
        let nested: StructuralRuleEvaluator.NestedSelection
        let inherited: [Int]
        let opaqueFields: [Int: [Int]]
        let identifierBounds: [Int: [Int]]
        let presenceLayouts: [Int]
        let bindings: [Int]
        let sourceTypePlans: [Int]
        let staticRuleIDs: [Int]
        let explicitClaims: [String]
        let typedFallback: Set<Int>
    }

    // Compose all exact selected profile applications once, including the separate sidecar mappings.
    // swiftlint:disable:next function_body_length
    static func makePlan(
        applications: [Application],
        resourceType: String,
        inventoryCoverage: String,
        staticCoverage: String = GeneratedStaticMobileObservationInvariants.coverageSHA256,
        typedOwnership: [[String]: TypedOwnership] = [:],
        explicitClaims: [String] = []
    ) -> Plan? {
        guard !applications.isEmpty, !resourceType.isEmpty, resourceType.utf8.allSatisfy({ $0 < 128 }),
              inventoryCoverage == GeneratedProfileValidation.coverageSHA256,
              staticCoverage == inventoryCoverage, GeneratedOpaqueIdentifierPlans.coverage == inventoryCoverage,
              GeneratedProfileValidation.identifierRootBoundsCoverageSHA256 == inventoryCoverage,
              Set(applications.map(\.identity)).count == applications.count else {
            return nil
        }
        var direct: [Int] = []
        var nested: [StructuralRuleEvaluator.NestedProfile] = []
        var inherited: [Int] = []
        var opaqueFields: [Int: [Int]] = [:]
        var identifierBounds: [Int: [Int]] = [:]
        var presenceLayouts: [Int] = []
        var bindings: [Int] = []
        var sourceTypePlans: [Int] = []
        var staticRuleIDs: [Int] = []
        var fallback: Set<Int> = []
        for application in applications {
            let typed = typedOwnership[application.identity] ?? .init()
            guard validate(application, resourceType: resourceType, typed: typed) else {
                return nil
            }
            let identity = application.identity
            guard let definition = GeneratedProfileValidation.structuralProfiles[identity],
                  let nestedDefinition = GeneratedProfileValidation.nestedStructuralProfiles[identity],
                  let inheritedDefinition = GeneratedProfileValidation.inheritedInvariantProfiles[identity],
                  let bindingIndex = GeneratedProfileValidation.requiredBindingProfiles[identity] else {
                      return nil
                  }
            direct += definition.fields
            nested.append(nestedDefinition)
            inherited += inheritedDefinition.fields
            if let bounds = GeneratedProfileValidation.identifierRootBoundsProfiles[identity] {
                guard bounds.allSatisfy({ field, ids in
                    inheritedDefinition.fields.contains(field) && Set(ids).count == ids.count
                        && ids.allSatisfy { application.unresolved.contains($0) && GeneratedProfileValidation.identifierRootBoundRules[$0]?.id == $0 }
                }) else {
                    return nil
                }
                for (field, ids) in bounds { identifierBounds[field, default: []] += ids }
            }
            for field in application.opaqueFields { opaqueFields[field.field, default: []] += field.rules }
            if let presence = StaticObservationPresenceEvaluator.application(for: identity) { presenceLayouts.append(presence.layout) }
            bindings += GeneratedProfileValidation.requiredBindingProfileShapes[bindingIndex].fields
            sourceTypePlans += GeneratedProfileValidation.requiredBindingSourceTypeHosts[identity]?.plans ?? []
            fallback.formUnion(application.typedFallback)
            staticRuleIDs += application.staticInvariant
        }
        return .init(
            resourceType: resourceType,
            identities: applications.map(\.identity),
            direct: unique(direct),
            nested: StructuralRuleEvaluator.nestedSelection(nested),
            inherited: unique(inherited),
            opaqueFields: opaqueFields.mapValues(unique),
            identifierBounds: identifierBounds.mapValues(unique),
            presenceLayouts: unique(presenceLayouts),
            bindings: unique(bindings),
            sourceTypePlans: unique(sourceTypePlans),
            staticRuleIDs: unique(staticRuleIDs),
            explicitClaims: explicitClaims,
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

extension ProfileAdmissionEvaluator {
    // Keep the exact disjoint ownership comparison together so no validation family can silently disappear.
    // swiftlint:disable:next function_body_length
    private static func validate(_ application: Application, resourceType: String, typed: TypedOwnership) -> Bool {
        let identity = application.identity
        guard identity.count == 3, identity.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 < 128 } }),
              let structural = GeneratedProfileValidation.structuralProfiles[identity], structural.resourceType.utf8.elementsEqual(resourceType.utf8),
              let nested = GeneratedProfileValidation.nestedStructuralProfiles[identity],
              let inherited = GeneratedProfileValidation.inheritedInvariantProfiles[identity],
              let bindingIndex = GeneratedProfileValidation.requiredBindingProfiles[identity],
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
        guard binding.resourceType.utf8.elementsEqual(resourceType.utf8),
              binding.fields.allSatisfy(GeneratedProfileValidation.requiredBindingFields.indices.contains) else {
            return false
        }
        let typedIDs = typed.ruleIDs
        let directIDs = structural.fields.flatMap { GeneratedProfileValidation.structuralFields[$0].checks.map(\.id) }
        let nestedIDs = nested.fields.flatMap { GeneratedProfileValidation.nestedStructuralFields[$0].checks.map(\.id) }
        let inheritedIDs = inherited.fields.flatMap { GeneratedProfileValidation.inheritedInvariantFields[$0].checks.map(\.id) }
        let bindingIDs = binding.fields.map { GeneratedProfileValidation.requiredBindingFields[$0].ruleID }
        let staticIDs = StaticMobileInvariantEvaluator.ruleIDs(for: identity)
        guard let disposition = GeneratedProfileValidation.snapshotRuleDispositions[identity],
              disposition == RuleDisposition(annotations: application.annotations, actorPolicy: application.actorPolicy),
              let sourceTypes = sourceTypeSelections(for: identity, resourceType: resourceType),
              validOpaque(application, canonical: structural.canonicalIdentity, fields: inherited.fields) else {
            return false
        }
        let choice = GeneratedProfileValidation.requiredBindingUCUMApplicability[identity].map { [$0.ruleID] } ?? []
        let fallback = Set(application.typedFallback)
        let presenceOverlap = Set(application.typedPresenceOverlap)
        let presenceRules = StaticObservationPresenceEvaluator.application(for: identity)?.rules ?? []
        let all = application.typed + application.structural + application.nested + application.inherited + application.binding
            + application.staticInvariant + application.opaque + application.presence + application.annotations
            + application.actorPolicy + application.unresolved
        return all.count == application.effectiveCount && Set(all).count == all.count
            && Set(directIDs).count == directIDs.count && Set(bindingIDs).count == bindingIDs.count
            && application.typedFallback.count == fallback.count
            && application.typed.sorted() == typedIDs.filter { !presenceOverlap.contains($0) }.sorted()
            && presenceOverlap == Set(typedIDs).intersection(presenceRules)
            && presenceOverlap == typed.presenceOverlap
            && application.typedPresenceOverlap.count == presenceOverlap.count
            && application.presence.sorted() == presenceRules.sorted()
            && fallback == Set(directIDs + bindingIDs).intersection(typedIDs)
            && fallback == typed.statusFallback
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
    private static func sourceTypeSelections(for hostIdentity: [String], resourceType: String) -> [SourceTypeSelection]? {
        guard let host = GeneratedProfileValidation.requiredBindingSourceTypeHosts[hostIdentity] else {
            return []
        }
        guard host.resourceType.utf8.elementsEqual(resourceType.utf8), Set(host.plans).count == host.plans.count else {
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

    // Builds a cache for an already selected set of exact single-snapshot applications.
    // nil denotes malformed coverage, as distinct from an empty result of evaluation.
    // swiftlint:disable:next discouraged_optional_collection
    static func makePlans(applications: [Application], resourceType: String, inventoryCoverage: String) -> [[String]: Plan]? {
        guard !applications.isEmpty, Set(applications.map(\.identity)).count == applications.count else {
            return nil
        }
        var result: [[String]: Plan] = [:]
        for application in applications {
            guard let plan = makePlan(applications: [application], resourceType: resourceType, inventoryCoverage: inventoryCoverage) else {
                return nil
            }
            result[application.identity] = plan
        }
        return result
    }

    /// A throwing boundary for a caller that has already selected the exact generated snapshot.
    /// No claim, imposed profile or target inference happens here. The caller retains unresolved coverage.
    static func failures(
        written: LosslessJSONValue,
        identity: [String],
        plans: [[String]: Plan],
        checkCancellation: () throws -> Void = { try Task.checkCancellation() }
    ) throws -> [ProducerDiagnostic] {
        try checkCancellation()
        guard identity.count == 3, identity.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 < 128 } }),
              let plan = plans[identity], plan.identities == [identity], let root = written.object,
              root["resourceType"]?.string?.utf8.elementsEqual(plan.resourceType.utf8) == true,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
            try checkCancellation()
            return []
        }
        var remaining = 4096
        let result = try evaluateCheckedRootThrowing(root, plan: plan, skipping: [], remaining: &remaining, checkCancellation: checkCancellation)
        let diagnostics = result.diagnostics(after: [])
        try checkCancellation()
        return diagnostics
    }

    /// Callers have checked the written resource type and modifier context and selected the exact plan.
    static func evaluateCheckedRoot(
        _ root: [String: LosslessJSONValue], plan: Plan, skipping: Set<Int>, remaining: inout Int
    ) -> AdmissionSummary {
        (try? evaluateCheckedRootThrowing(root, plan: plan, skipping: skipping, remaining: &remaining)) ?? .init()
    }

    static func evaluateCheckedRootThrowing(
        _ root: [String: LosslessJSONValue],
        plan: Plan,
        skipping: Set<Int>,
        remaining: inout Int,
        checkCancellation: () throws -> Void = { try Task.checkCancellation() }
    ) throws -> AdmissionSummary {
        try checkCancellation()
        var failures: [AdmissionFailure] = []
        StructuralRuleEvaluator.collectFailures(
            root, fields: (plan.direct, plan.nested), skipping: skipping, remaining: &remaining, into: &failures
        )
        InheritedInvariantEvaluator.collectFailures(
            root,
            fields: plan.inherited,
            opaque: plan.opaqueFields,
            remaining: &remaining,
            into: &failures,
            identifierBounds: plan.identifierBounds,
            skipping: skipping
        )
        if !plan.staticRuleIDs.isEmpty {
            StaticMobileInvariantEvaluator.collectFailures(root, ruleIDs: plan.staticRuleIDs, remaining: &remaining, into: &failures)
        }
        StaticObservationPresenceEvaluator.collectFailures(root, layouts: plan.presenceLayouts, remaining: &remaining, into: &failures)
        try RequiredBindingEvaluator.collectFailuresThrowing(
            root, fields: plan.bindings, skipping: skipping, remaining: &remaining, into: &failures, checkCancellation: checkCancellation
        )
        RequiredBindingEvaluator.collectSourceTypeFailures(root, plans: plan.sourceTypePlans, remaining: &remaining, into: &failures)
        try checkCancellation()
        guard !failures.isEmpty else {
            return .init()
        }
        var seen: Set<AdmissionFailure> = []
        return .init(failures: failures.filter { seen.insert($0).inserted })
    }
}
