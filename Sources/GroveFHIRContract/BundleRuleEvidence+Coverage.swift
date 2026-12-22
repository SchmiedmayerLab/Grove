//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension BundleRuleEvidence {
    package typealias EnvelopeCoverage = ProfileCoverage

    package struct Finding: Equatable, Sendable {
        package enum Status: Hashable, Sendable {
            case verified
            case failed
            case notApplicable
            case unresolved
        }

        package let rule: ProfileRuleIdentity
        package let status: Status
        /// Original Bundle entry indices involved in this application. Root-only rules have no indices.
        package let entryIndices: [Int]
        /// Original resource-relative location when this rule has a single written occurrence.
        package let resourceLocation: String?

        init(rule: ProfileRuleIdentity, status: Status, entryIndices: [Int], resourceLocation: String? = nil) {
            self.rule = rule
            self.status = status
            self.entryIndices = entryIndices
            self.resourceLocation = resourceLocation
        }
    }

    /// Reconciled coverage for one active profile. The source reports retain the occurrence details.
    package struct ProfileCoverage: Equatable, Sendable {
        package let verifiedRuleIDs: [Int]
        package let failedRuleIDs: [Int]
        package let notApplicableRuleIDs: [Int]
        package let unresolvedRuleIDs: [Int]
        package let annotationRuleIDs: [Int]
        package let actorPolicyRuleIDs: [Int]
        package let unresolvedReferenceIDs: [Int]

        /// Rules with a reconciled instance verdict.
        package var executedRuleIDs: [Int] { (verifiedRuleIDs + failedRuleIDs).sorted() }
    }

    struct ActiveConversionProofs {
        var source: ConversionProvenanceValidation.OccurrencePlan.Proof?
        var version: ConversionProvenanceValidation.OccurrencePlan.Proof?
        var activity: ConversionProvenanceValidation.OccurrencePlan.Proof?
        var rootAgent: ConversionProvenanceValidation.OccurrencePlan.Proof?
        var deviceAlternatives: DeviceAlternatives?
        var time: ConversionProvenanceValidation.OccurrencePlan.Proof?

        var references: [ReferenceObligation.Reference] {
            (source?.references ?? []) + (version?.references ?? []) + (activity?.references ?? []) + (rootAgent?.references ?? [])
        }
    }

    private struct CoverageScope {
        let identity: [String]
        let inventorySHA256: String
        let ruleIDs: [Int]
        let referenceIDs: [Int]
        let nonModifierRuleIDs: [Int]
    }

    private struct ReferenceCoverage {
        let unresolvedIDs: [Int]

        init?(for profile: Profile, in expected: [Int]) {
            let expectedReferences = Set(expected)
            let absentReferences = Set(profile.inapplicableReferences.map(\.id))
            let verifiedReferences = Set(profile.verifiedReferences.map(\.id))
            let accountedReferences = absentReferences.union(verifiedReferences)
            guard expectedReferences.count == expected.count, expected.count == profile.effectiveReferenceCount,
                  absentReferences.count == profile.inapplicableReferences.count,
                  verifiedReferences.count == profile.verifiedReferences.count,
                  absentReferences.isDisjoint(with: verifiedReferences),
                  accountedReferences.isSubset(of: expectedReferences) else {
                return nil
            }
            unresolvedIDs = expected.filter { !accountedReferences.contains($0) }
        }
    }

    private struct ReconciledFindings {
        private(set) var outcomes: [Int: Set<Finding.Status>] = [:]
        private var fingerprints: [Int: String] = [:]
        private var mismatches: Set<Int>

        init(
            profile: Profile,
            structure: StructuralProfileEvidence,
            bindings: RequiredBindingProfileEvidence,
            graphFingerprintMismatches: Set<Int>
        ) {
            mismatches = graphFingerprintMismatches
            for finding in profile.findings {
                record(finding.rule.id, finding.status, fingerprint: finding.rule.fingerprint)
            }
            for finding in structure.findings {
                record(finding.rule, passed: finding.passed)
            }
            for finding in structure.invariantFindings {
                record(finding.rule, passed: finding.passed)
            }
            for finding in bindings.findings {
                let occurrences = finding.occurrences
                let status: Finding.Status
                if occurrences.contains(where: { $0.membership == .nonmember }) {
                    status = .failed
                } else if occurrences.isEmpty || occurrences.contains(where: { $0.membership == .unresolved }) {
                    status = .unresolved
                } else {
                    status = .verified
                }
                record(finding.ruleID, status, fingerprint: finding.fingerprint)
            }
            for id in structure.notApplicableRuleIDs + bindings.notApplicableRuleIDs {
                record(id, .notApplicable)
            }
            for id in structure.unresolvedRuleIDs + bindings.unresolvedRuleIDs {
                record(id, .unresolved)
            }
        }

        func status(for id: Int) -> Finding.Status {
            BundleRuleEvidence.reconciledStatus(outcomes[id] ?? [], fingerprintsAgree: !mismatches.contains(id))
        }

        private mutating func record(_ id: Int, _ status: Finding.Status, fingerprint: String? = nil) {
            outcomes[id, default: []].insert(status)
            if let fingerprint, let earlier = fingerprints.updateValue(fingerprint, forKey: id), earlier != fingerprint {
                mismatches.insert(id)
            }
        }

        private mutating func record(_ rule: ProfileRuleIdentity, passed: Bool) {
            record(rule.id, passed ? .verified : .failed, fingerprint: rule.fingerprint)
        }
    }

    static func reconcileActiveEnvelope(
        profile: Profile,
        structure: StructuralProfileEvidence,
        bindings: RequiredBindingProfileEvidence
    ) -> EnvelopeCoverage? {
        reconcile(
            profile: profile,
            structure: structure,
            bindings: bindings,
            scope: CoverageScope(
                identity: GeneratedProfileValidation.exchangeEnvelopeIdentity,
                inventorySHA256: GeneratedProfileValidation.exchangeEnvelopeCoverageSHA256,
                ruleIDs: GeneratedProfileValidation.exchangeEnvelopeRuleIDs,
                referenceIDs: GeneratedProfileValidation.exchangeEnvelopeReferenceIDs,
                nonModifierRuleIDs: GeneratedProfileValidation.exchangeEnvelopeNonModifierRuleIDs
            )
        )
    }

    static func reconcileActiveProvenance(
        profile: Profile,
        structure: StructuralProfileEvidence,
        bindings: RequiredBindingProfileEvidence,
        proofs: ActiveConversionProofs
    ) -> ProfileCoverage? {
        let digest = GeneratedProfileValidation.activeConversionCoverage
        guard profile.identity.count == 3,
              BundleRuleAttributionCatalog.inventorySHA256 == digest,
              let selected = BundleRuleAttributionCatalog.profile(canonical: profile.identity[1]),
              selected.identity == profile.identity,
              selected.effectiveRuleCount == profile.effectiveRuleCount,
              selected.effectiveReferenceCount == profile.effectiveReferenceCount,
              let application = GeneratedProfileValidation.activeConversionApplications.first(where: {
                  $0.identity == selected.identity
              }),
              application.effectiveCount == selected.effectiveRuleCount,
              let referenceIDs = GeneratedProfileValidation.activeConversionReferenceIDs[selected.identity],
              let nonModifierRuleIDs = GeneratedProfileValidation.activeConversionNonModifierRuleIDs[selected.identity],
              let absenceGroups = GeneratedProfileValidation.activeConversionReferenceAbsenceGroups[selected.identity],
              let timeReferences = GeneratedProfileValidation.activeConversionTimeReferences[selected.identity],
              hasEligibleConversionReferences(profile, structure: structure, bindings: bindings, time: timeReferences, proofs: proofs) else {
            return nil
        }
        let absenceRoster = absenceGroups.flatMap(\.references) + [timeReferences.occurredPeriod]
        let alternatives = profile.inapplicableReferences.filter { !absenceRoster.contains($0) }
        guard alternatives == (proofs.deviceAlternatives?.references ?? []),
              proofs.deviceAlternatives?.matches(profile, structure: structure, rootAgent: proofs.rootAgent) ?? true else {
            return nil
        }
        let ruleIDs = application.effectiveRuleIDs.sorted()
        guard selected.referenceObligations.allSatisfy({ obligation in
            ruleIDs.contains(obligation.typeRule.id) && obligation.references.allSatisfy { referenceIDs.contains($0.id) }
        }) else {
            return nil
        }
        let graphFingerprintMismatches = Set(profile.findings.compactMap { finding -> Int? in
            let id = finding.rule.id
            return selected.fingerprints[id] == finding.rule.fingerprint ? nil : id
        })
        // A scoped match only describes a target occurrence. Reference closure remains outstanding.
        return reconcile(
            profile: profile,
            structure: structure,
            bindings: bindings,
            graphFingerprintMismatches: graphFingerprintMismatches,
            scope: CoverageScope(
                identity: application.identity,
                inventorySHA256: digest,
                ruleIDs: ruleIDs,
                referenceIDs: referenceIDs,
                nonModifierRuleIDs: nonModifierRuleIDs
            )
        )
    }

    private static func hasEligibleConversionReferences(
        _ profile: Profile,
        structure: StructuralProfileEvidence,
        bindings: RequiredBindingProfileEvidence,
        time: ConversionTimeReferences,
        proofs: ActiveConversionProofs
    ) -> Bool {
        let identity = profile.identity
        guard let role = GeneratedProfileValidation.activeConversionRoleReferences[identity],
              let agent = GeneratedProfileValidation.activeConversionAgentShapes[identity],
              let sourcePlan = GeneratedProfileValidation.activeConversionLogicalSources[identity],
              let versionPlan = GeneratedProfileValidation.activeConversionRecordVersions[identity],
              time.accepts(proofs.time, profile: profile, structure: structure, bindings: bindings),
              sourcePlan.accepts(proofs.source, profile: profile, structure: structure, bindings: bindings),
              versionPlan.accepts(proofs.version, profile: profile, structure: structure, bindings: bindings) else {
            return false
        }
        if let activity = GeneratedProfileValidation.activeConversionActivities[identity] {
            guard activity.accepts(proofs.activity, profile: profile, structure: structure, bindings: bindings) else {
                return false
            }
        } else if proofs.activity != nil {
            return false
        }
        if let rootAgent = GeneratedProfileValidation.activeConversionRootAgentBindings[identity] {
            guard rootAgent.accepts(proofs.rootAgent, profile: profile, structure: structure, bindings: bindings, shape: agent) else {
                return false
            }
        } else if proofs.rootAgent != nil {
            return false
        }
        let datatypeReferences = agent.verifiedReferences(in: structure, identity: identity)
        if datatypeReferences.isEmpty {
            let ids = agent.ruleIDs
            guard !structure.findings.contains(where: { ids.contains($0.rule.id) }),
                  !structure.invariantFindings.contains(where: { ids.contains($0.rule.id) }) else {
                return false
            }
        }
        return time.containsOnlyEligibleReferences(
            profile,
            verifiedAdditional: role.verified(by: bindings, identity: identity) + datatypeReferences,
            requiresAdditional: !datatypeReferences.isEmpty,
            requiredReferences: proofs.references
        )
    }

    private static func reconcile(
        profile: Profile,
        structure: StructuralProfileEvidence,
        bindings: RequiredBindingProfileEvidence,
        graphFingerprintMismatches: Set<Int> = [],
        scope: CoverageScope
    ) -> ProfileCoverage? {
        let identity = scope.identity
        let digest = scope.inventorySHA256
        let ruleIDs = scope.ruleIDs
        let expectedRules = Set(ruleIDs)
        guard profile.identity == identity, structure.identity == identity, bindings.identity == identity,
              digest == GeneratedProfileValidation.coverageSHA256,
              structure.inventorySHA256 == digest, bindings.inventorySHA256 == digest,
              expectedRules.count == ruleIDs.count, ruleIDs.count == profile.effectiveRuleCount,
              structure.effectiveRuleCount == ruleIDs.count,
              let references = ReferenceCoverage(for: profile, in: scope.referenceIDs),
              let disposition = GeneratedProfileValidation.snapshotRuleDispositions[identity] else {
            return nil
        }
        let findings = ReconciledFindings(
            profile: profile,
            structure: structure,
            bindings: bindings,
            graphFingerprintMismatches: graphFingerprintMismatches
        )
        guard findings.outcomes.keys.allSatisfy(expectedRules.contains) else {
            return nil
        }

        // These declarations describe how to interpret the snapshot fields. An
        // explicit false is metadata, and cannot override a runtime disposition.
        var declaredAnnotations = disposition.annotations + scope.nonModifierRuleIDs
        if identity == GeneratedProfileValidation.exchangeEnvelopeIdentity {
            // This condition can refer to either occurrence of the same inherited invariant.
            // Keep both checks mandatory. The annotation adds no instance verdict.
            if GeneratedProfileValidation.exchangeEnvelopeEntryKeyConditionCandidates.allSatisfy({ id in
                findings.status(for: id) == .verified
            }) {
                declaredAnnotations.append(GeneratedProfileValidation.exchangeEnvelopeEntryKeyConditionID)
            }
        }
        let annotations = Set(declaredAnnotations.filter { findings.outcomes[$0] == nil })
        let actorPolicy = Set(disposition.actorPolicy.filter { findings.outcomes[$0] == nil })
        guard annotations.isDisjoint(with: actorPolicy), annotations.union(actorPolicy).isSubset(of: expectedRules) else {
            return nil
        }
        var classified: [Finding.Status: [Int]] = [:]
        for id in ruleIDs where !annotations.contains(id) && !actorPolicy.contains(id) {
            let status = findings.status(for: id)
            classified[status, default: []].append(id)
        }
        return ProfileCoverage(
            verifiedRuleIDs: classified[.verified] ?? [],
            failedRuleIDs: classified[.failed] ?? [],
            notApplicableRuleIDs: classified[.notApplicable] ?? [],
            unresolvedRuleIDs: classified[.unresolved] ?? [],
            annotationRuleIDs: annotations.sorted(),
            actorPolicyRuleIDs: actorPolicy.sorted(),
            unresolvedReferenceIDs: references.unresolvedIDs
        )
    }

    static func reconciledStatus(_ outcomes: Set<Finding.Status>, fingerprintsAgree: Bool) -> Finding.Status {
        guard fingerprintsAgree else {
            return .unresolved
        }
        if outcomes.contains(.failed) {
            return .failed
        }
        return outcomes.count == 1 ? outcomes.first ?? .unresolved : .unresolved
    }
}


extension BundleRuleEvidence {
    package struct ObservationEvidence: Equatable, Sendable {
        package struct Application: Equatable, Sendable {
            package let structure: StructuralProfileEvidence
            package let requiredBindings: RequiredBindingProfileEvidence
            package let inapplicableReferences: [ReferenceObligation.Reference]
            package let coverage: ProfileCoverage
        }

        package let entryIndex: Int
        package let scopedValidation: ProfileValidationResult
        /// The digest covers the canonical original Observation, including primitive companions.
        package let heartRate: HeartRateRuleEvidence?
        package let applications: [Application]
    }

    static func observations(
        in root: [String: LosslessJSONValue], indices: [Int], proofs: GraphTargetProfileProofs?
    ) -> [ObservationEvidence] {
        guard !indices.isEmpty, !Task.isCancelled, let proofs, root["_entry"] == nil, root["_resourceType"] == nil,
              BundleWrittenEntryChecks.hasProfileOnlyMeta(in: root, canonical: GeneratedProfileValidation.exchangeEnvelopeIdentity[1]),
              proofs.matchesObservationRoot(root), let entries = root["entry"]?.array else {
            return []
        }
        let composed: [ObservationEvidence] = indices.compactMap { index in
            guard !Task.isCancelled, entries.indices.contains(index),
                  entries[index].object?["_resource"] == nil,
                  let source = proofs.observationSource(at: index),
                  let written = entries[index].object?["resource"], let resource = written.object,
                  let (profile, _) = ScalarObservationProfile.claim(in: resource),
                  profile.isHeartRate || profile.facts.mobileProfile == GeneratedProfileValidation.bloodPressure.mobileProfile,
                  profile.isHeartRate == (source.heartRate != nil),
                  let structure = StructuralRuleEvaluator.scalarEvidence(written, original: written.canonicalBytes()) else {
                return nil
            }
            if let typed = source.heartRate {
                guard typed.observationSHA256 == structure.observationSHA256,
                      typed.inventorySHA256 == GeneratedProfileValidation.coverageSHA256,
                      typed.profiles.map(\.identity) == structure.profiles.map(\.identity) else {
                    return nil
                }
            }
            var applications: [ObservationEvidence.Application] = []
            for snapshot in structure.profiles {
                let typed = source.heartRate?.profiles.first { $0.identity == snapshot.identity }
                let copy = source.copies.first { $0.identity == snapshot.identity }
                guard let application = observationApplication(
                    written, index: index, structure: snapshot, typed: typed, copy: copy
                ) else {
                    return nil
                }
                applications.append(application)
            }
            return .init(entryIndex: index, scopedValidation: source.result, heartRate: source.heartRate, applications: applications)
        }
        return Task.isCancelled ? [] : composed
    }

    private static func observationApplication(
        _ written: LosslessJSONValue,
        index: Int,
        structure: StructuralProfileEvidence,
        typed: HeartRateRuleEvidence.Profile?,
        copy: Profile?
    ) -> ObservationEvidence.Application? {
        let identity = structure.identity
        // The inherited vital-signs roster is shared. BP never receives heart-rate predicate outcomes.
        let shared = GeneratedProfileValidation.bloodPressure.inheritedProfiles.contains(identity[1])
        let applications = typed != nil || shared
            ? GeneratedProfileValidation.heartRateAdmissionApplications : GeneratedProfileValidation.observationAdmissionApplications
        guard !Task.isCancelled,
              GeneratedProfileValidation.heartRateAdmissionCoverageSHA256 == GeneratedProfileValidation.coverageSHA256,
              let application = applications.first(where: { $0.identity == identity }),
              let roster = GeneratedProfileValidation.wearableObservationScopes[identity],
              let groups = GeneratedProfileValidation.observationReferenceAbsenceGroups[identity],
              let root = written.object,
              structure.unresolvedReferenceCount == roster.references.count,
              let bindings = RequiredBindingEvaluator.evaluate(written, profileIdentity: identity) else {
            return nil
        }
        let absent = groups.filter { $0.isAbsent(in: root) }.flatMap(\.references).sorted { $0.id < $1.id }
        var findings = copy?.findings ?? []
        if let typed {
            for finding in typed.findings.values {
                findings.append(.init(rule: finding.rule, status: finding.passed ? .verified : .failed, entryIndices: [index]))
            }
        }
        let profile = Profile(
            identity: identity,
            effectiveRuleCount: application.effectiveCount,
            effectiveReferenceCount: roster.references.count,
            findings: findings,
            inapplicableReferences: absent,
            verifiedReferences: copy?.verifiedReferences ?? []
        )
        let scope = CoverageScope(
            identity: identity,
            inventorySHA256: GeneratedProfileValidation.observationAdmissionCoverageSHA256,
            ruleIDs: application.effectiveRuleIDs.sorted(),
            referenceIDs: roster.references,
            nonModifierRuleIDs: roster.nonModifiers
        )
        guard let coverage = reconcile(profile: profile, structure: structure, bindings: bindings, scope: scope) else {
            return nil
        }
        return .init(structure: structure, requiredBindings: bindings, inapplicableReferences: absent, coverage: coverage)
    }
}
