//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
package import Foundation

/// Scoped evidence for an already checked Bundle and its original received bytes.
package struct BundleRuleEvidence: Equatable, Sendable {
    package struct Finding: Equatable, Sendable {
        package enum Status: Equatable, Sendable {
            case verified
            case failed
            case notApplicable
            case unresolved
        }

        package let rule: ProfileRuleIdentity
        package let status: Status
        /// Original Bundle entry indices involved in this application. Root-only rules have no indices.
        package let entryIndices: [Int]
    }

    package struct Profile: Equatable, Sendable {
        package let identity: [String]
        package let effectiveRuleCount: Int
        package let effectiveReferenceCount: Int
        package let findings: [Finding]
        package var unmappedRuleCount: Int { effectiveRuleCount - findings.count }
        package let inapplicableReferences: [ReferenceObligation.Reference]
        package let verifiedReferences: [ReferenceObligation.Reference]
        package var unverifiedReferenceCount: Int { effectiveReferenceCount - inapplicableReferences.count - verifiedReferences.count }
        package var complete: Bool { false }

        init(
            identity: [String], effectiveRuleCount: Int, effectiveReferenceCount: Int,
            findings: [Finding], inapplicableReferences: [ReferenceObligation.Reference] = [],
            verifiedReferences: [ReferenceObligation.Reference] = []
        ) {
            self.identity = identity
            self.effectiveRuleCount = effectiveRuleCount
            self.effectiveReferenceCount = effectiveReferenceCount
            self.findings = findings
            self.inapplicableReferences = inapplicableReferences
            self.verifiedReferences = verifiedReferences
        }
    }

    /// A target's scoped native result, independent of outstanding reference-profile conformance.
    package struct Target: Equatable, Sendable {
        package enum Status: Equatable, Sendable {
            case verified
            case missing
            case ambiguous
            case mismatched
            case unsupported
            case invalid
            case unresolved
        }

        package let location: String
        package let expectedProfiles: [String]
        package let entryIndex: Int?
        package let status: Status
    }

    package struct ReferenceObligation: Equatable, Sendable {
        package struct Reference: Equatable, Sendable {
            package let id: Int
            package let canonical: String
            package let fingerprint: String
            package let resolution: String
        }

        package let element: String
        package let typeRule: ProfileRuleIdentity
        package let references: [Reference]
        /// The scoped target proof does not establish the full target profile closure.
        package var complete: Bool { false }
    }

    struct ReferenceAbsenceGroup: Sendable {
        enum Scope: Sendable {
            case root
            case identifier
            case entry
        }

        let scope: Scope
        let member: String
        let references: [ReferenceObligation.Reference]

        func isAbsent(in root: [String: LosslessJSONValue]) -> Bool {
            func missing(_ member: String, in object: [String: LosslessJSONValue]) -> Bool {
                object[member] == nil && object["_" + member] == nil
            }

            switch scope {
            case .root:
                return missing(member, in: root)
            case .identifier:
                if missing("identifier", in: root) { return true }
                guard root["_identifier"] == nil, let identifier = root["identifier"]?.object else { return false }
                return missing(member, in: identifier)
            case .entry:
                guard root["_entry"] == nil, let entries = root["entry"]?.array, !entries.isEmpty else { return false }
                return entries.allSatisfy { entry in
                    guard let object = entry.object else { return false }
                    return missing(member, in: object)
                }
            }
        }
    }

    struct PrimitiveReferenceCheck: Sendable {
        enum Scope: Sendable {
            case root
            case entryFullURL
        }

        let scope: Scope
        let member: String
        let ruleID: Int
        let reference: ReferenceObligation.Reference

        func established(
            in root: [String: LosslessJSONValue], findings: [Finding], checkedEntryURLs: [String?]? = nil
        ) -> Bool {
            guard findings.contains(where: { $0.rule.id == ruleID && $0.status == .verified }) else { return false }
            // Extensions on the primitive create separate datatype obligations.
            switch scope {
            case .root:
                return root["_" + member] == nil && root[member]?.string != nil
            case .entryFullURL:
                guard root["_entry"] == nil, let written = root["entry"]?.array, !written.isEmpty,
                      let checked = checkedEntryURLs, written.count == checked.count else { return false }
                // Graph validation established the decoded deterministic UUID URNs.
                // Require byte equality to establish the same claim for the original string.
                return zip(written, checked).allSatisfy { entry, expected in
                    guard let object = entry.object, object["_" + member] == nil,
                          let raw = object[member]?.string, let expected else { return false }
                    return raw.utf8.elementsEqual(expected.utf8)
                }
            }
        }
    }

    package struct EntryKeyStructure: Equatable, Sendable {
        package let entryIndex: Int
        package let extensionIndex: Int
        package let structure: StructuralProfileEvidence
    }

    package struct ProvenanceEvidence: Equatable, Sendable {
        package let entryIndex: Int
        package let profile: Profile?
        package let scopedValidation: ProfileValidationResult.Outcome
        /// Unsupported conversion claims have no scoped target checks.
        package let supportsTargetInspection: Bool
        package let targets: [Target]
        package let referenceObligations: [ReferenceObligation]
    }

    package let bundleSHA256: Data
    package let inventorySHA256: String
    package let bundle: Profile
    /// Scoped generated witnesses retain the original occurrence paths and their unresolved rules.
    package let bundleStructure: StructuralProfileEvidence?
    package let bundleRequiredBindings: RequiredBindingProfileEvidence?
    package let entryKeyStructures: [EntryKeyStructure]
    package let provenances: [ProvenanceEvidence]
    package let uninspectedEntryIndices: [Int]
    package var complete: Bool { false }
}

extension BundleRuleEvidence {
    /// Receives observations from the normal profile traversal. The graph has already executed its
    /// structural checks and retained the original input; no independent graph validation is performed.
    struct Recorder {
        private static let entryElementRule = 16836

        private let graph: ExchangeGraph
        private let profile: BundleRuleAttributionCatalog.Profile
        private let inventorySHA256: String
        private let root: [String: LosslessJSONValue]
        private let retraction: RetractionProfileInspection.Checked?
        private var indicesByType: [String: [Int]] = [:]
        private var allIndices: [Int] = []
        private var entryKeys: [Int: BundleWrittenEntryChecks.IdentifierPair] = [:]
        private var entryHasOnlyKeyExtension: Set<Int> = []
        private var entryKeyStructures: [EntryKeyStructure] = []
        private var entriesWithoutLinks: Set<Int> = []
        private var repeatedIdentity: Set<Int> = []
        private var concreteClaims: Set<Int> = []
        private var exactClaimMode: Set<Int> = []
        private var provenances: [ProvenanceEvidence] = []
        private var uninspected: [Int] = []

        init?(graph: ExchangeGraph, root: [String: LosslessJSONValue], retraction: RetractionProfileInspection.Checked? = nil) {
            guard root["resourceType"]?.string == "Bundle", root["type"]?.string == "collection",
                  root["implicitRules"] == nil, root["_implicitRules"] == nil,
                  let claim = Self.singleClaim(root), let inventorySHA256 = BundleRuleAttributionCatalog.inventorySHA256 else {
                return nil
            }
            let profile: BundleRuleAttributionCatalog.Profile
            if graph.kind == .retraction {
                guard let selected = retraction?.catalog, claim.utf8.elementsEqual(selected.identity[1].utf8) else {
                    return nil
                }
                profile = selected
            } else {
                guard graph.kind == .active,
                      claim.utf8.elementsEqual("https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-exchange-bundle".utf8),
                      let selected = BundleRuleAttributionCatalog.profile(canonical: claim) else {
                    return nil
                }
                profile = selected
            }
            self.graph = graph
            self.profile = profile
            self.inventorySHA256 = inventorySHA256
            self.root = root
            self.retraction = retraction
        }

        mutating func observe(
            index: Int,
            written: LosslessJSONValue?,
            result: ProfileValidationResult?,
            targets: [Target],
            retraction: RetractionProfileInspection.Checked? = nil
        ) {
            allIndices.append(index)
            guard let entry = written?.object,
                  let resource = entry["resource"]?.object, let type = resource["resourceType"]?.string else {
                uninspected.append(index)
                return
            }
            indicesByType[type, default: []].append(index)
            inspectWrittenEntry(entry, resource: resource, type: type, index: index)
            guard let result else {
                uninspected.append(index)
                return
            }
            if type == "Provenance" {
                if graph.kind == .retraction {
                    provenances.append(Self.retractionProvenance(index: index, root: resource, checked: retraction, outcome: result.outcome))
                } else {
                    provenances.append(Self.provenance(index: index, root: resource, result: result, targets: targets))
                }
            }
        }

        private mutating func inspectWrittenEntry(
            _ entry: [String: LosslessJSONValue], resource: [String: LosslessJSONValue], type: String, index: Int
        ) {
            if entry["link"] == nil, entry["_link"] == nil {
                entriesWithoutLinks.insert(index)
            }
            if let key = BundleWrittenEntryChecks.identifier(
                in: entry, url: "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
            ) {
                entryKeys[index] = key
                if hasExactActiveEnvelope, !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
                   let evidence = BundleWrittenEntryChecks.entryKeyStructure(in: entry) {
                    entryKeyStructures.append(.init(entryIndex: index, extensionIndex: evidence.offset, structure: evidence.structure))
                }
                if entry["extension"]?.array?.count == 1 {
                    entryHasOnlyKeyExtension.insert(index)
                }
                let repeatedURL: String?
                switch type {
                case "Provenance":
                    repeatedURL = Canonicals.recordVersionValue
                case "QuestionnaireResponse":
                    repeatedURL = Canonicals.contextSnapshotValue
                default:
                    repeatedURL = nil
                }
                if let repeatedURL, BundleWrittenEntryChecks.identifier(in: resource, url: repeatedURL) == key {
                    repeatedIdentity.insert(index)
                }
            }
            let claims = BundleWrittenEntryChecks.claims(in: resource)
            if !claims.isEmpty {
                concreteClaims.insert(index)
                if graph.kind == .retraction, type == "Provenance" {
                    let expected = ExchangeGraph.canonicalStrings(ProfileClaims.retractionProvenanceProfiles)
                    if claims.count == 1, expected.count == 1, claims[0].utf8.elementsEqual(expected[0].utf8) {
                        exactClaimMode.insert(index)
                    }
                } else if BundleWrittenEntryChecks.matchesMode(claims, type: type) {
                    exactClaimMode.insert(index)
                }
            }
        }

        func finish() -> BundleRuleEvidence {
            let findings = bundleFindings()
            let written = LosslessJSONValue.object(root)
            return BundleRuleEvidence(
                bundleSHA256: Data(SHA256.hash(data: graph.json)),
                inventorySHA256: inventorySHA256,
                bundle: .init(
                    identity: profile.identity,
                    effectiveRuleCount: profile.effectiveRuleCount,
                    effectiveReferenceCount: profile.effectiveReferenceCount,
                    findings: findings,
                    inapplicableReferences: inapplicableReferences(),
                    verifiedReferences: verifiedReferences(findings)
                ),
                bundleStructure: bundleStructure(written, findings: findings),
                bundleRequiredBindings: hasExactActiveEnvelope
                    ? RequiredBindingEvaluator.evaluate(written, profileIdentity: profile.identity) : nil,
                entryKeyStructures: entryKeyStructures,
                provenances: provenances,
                uninspectedEntryIndices: uninspected
            )
        }

        private func bundleStructure(_ written: LosslessJSONValue, findings: [Finding]) -> StructuralProfileEvidence? {
            guard hasExactActiveEnvelope,
                  let structure = StructuralRuleEvaluator.evaluate(written, profileIdentity: profile.identity) else { return nil }
            let id = Self.entryElementRule
            // The generic reader cannot inspect the abstract Resource child. Reuse
            // the checked graph's proof of a concrete non-ID child for every entry.
            guard structure.identity == profile.identity, structure.inventorySHA256 == inventorySHA256,
                  structure.unresolvedRuleIDs.contains(id),
                  !structure.findings.contains(where: { $0.rule.id == id }),
                  !structure.invariantFindings.contains(where: { $0.rule.id == id }),
                  !structure.notApplicableRuleIDs.contains(id),
                  let finding = findings.first(where: { $0.rule.id == id && $0.status == .verified }),
                  let entryCount = root["entry"]?.array?.count, entryCount > 0,
                  finding.entryIndices.elementsEqual(0..<entryCount),
                  let inherited = GeneratedProfileValidation.inheritedInvariantProfiles[profile.identity],
                  let rule = inherited.fields.lazy.flatMap({ GeneratedProfileValidation.inheritedInvariantFields[$0].checks })
                    .first(where: { $0.id == id && $0.predicate == .element }),
                  let canonicalProfile = GeneratedProfileValidation.structuralProfiles[profile.identity]?.canonicalIdentity,
                  ProfileRuleIdentity.bound(id: id, canonicalRule: rule.canonicalRule, canonicalProfile: canonicalProfile) == finding.rule,
                  StructuralRuleEvaluator.modifierContextIsKnown(written) else { return structure }
            let entryFindings = finding.entryIndices.map {
                InheritedInvariantFinding(rule: finding.rule, occurrenceIndices: [$0], passed: true)
            }
            return StructuralProfileEvidence(
                identity: structure.identity,
                inventorySHA256: structure.inventorySHA256,
                findings: structure.findings,
                invariantFindings: structure.invariantFindings + entryFindings,
                unresolvedRuleIDs: structure.unresolvedRuleIDs.filter { $0 != id },
                notApplicableRuleIDs: structure.notApplicableRuleIDs,
                effectiveRuleCount: structure.effectiveRuleCount,
                unmappedRuleCount: structure.unmappedRuleCount,
                unresolvedReferenceCount: structure.unresolvedReferenceCount,
                requiredImposedProfiles: structure.requiredImposedProfiles,
                unresolvedProfileReferenceIDs: structure.unresolvedProfileReferenceIDs
            )
        }

        private var hasExactActiveEnvelope: Bool {
            graph.kind == .active && profile.identity == GeneratedProfileValidation.exchangeEnvelopeIdentity
                && inventorySHA256 == GeneratedProfileValidation.exchangeEnvelopeCoverageSHA256
        }

        private func verifiedReferences(_ findings: [Finding]) -> [ReferenceObligation.Reference] {
            guard hasExactActiveEnvelope else { return [] }
            let checkedEntryURLs = graph.bundle.entry?.map { $0.fullUrl?.value?.url.absoluteString }
            return GeneratedProfileValidation.exchangePrimitiveReferences
                .filter { $0.established(in: root, findings: findings, checkedEntryURLs: checkedEntryURLs) }.map(\.reference)
        }

        private func inapplicableReferences() -> [ReferenceObligation.Reference] {
            guard hasExactActiveEnvelope else { return [] }
            return GeneratedProfileValidation.exchangeReferenceAbsenceGroups
                .filter { $0.isAbsent(in: root) }.flatMap(\.references).sorted { $0.id < $1.id }
        }

        private func bundleFindings() -> [Finding] {
            if let retraction {
                return retractionFindings(retraction)
            }
            let provenance = indices(["Provenance"])
            let output = indices([
                "Observation", "DocumentReference", "Specimen", "VisionPrescription", "MedicationAdministration", "MedicationStatement"
            ])
            let adapterOutput = indices(["Specimen", "VisionPrescription", "MedicationAdministration", "MedicationStatement"])
            // Each mapped graph rule below follows from the validated collection, entry identity,
            // resource policy, record partition or direct-profile-claim checks.
            var findings: [Finding] = []
            func add(_ id: Int, _ status: Finding.Status, _ indices: [Int] = []) {
                if let finding = Self.finding(profile, id, status, indices) {
                    findings.append(finding)
                }
            }
            func entries(_ id: Int, _ indices: [Int], verified: Bool = true) {
                add(id, indices.isEmpty ? .notApplicable : verified ? .verified : .unresolved, indices)
            }
            func scoped(_ id: Int, _ indices: [Int], proved: Set<Int>) {
                entries(id, indices, verified: indices.allSatisfy(proved.contains))
            }
            if WearableProfileValidator.collectionTotalDiagnostic(root) != nil {
                add(16686, .failed)
            } else {
                add(16686, root["total"] == nil && root["_total"] == nil ? .verified : .unresolved)
            }
            for id in 16687...16690 { entries(id, allIndices) }
            for id in 16691...16694 { add(id, .notApplicable) }
            entries(16695, allIndices)
            entries(16696, allIndices, verified: entryKeys.count == allIndices.count && Set(entryKeys.values).count == allIndices.count)
            entries(16697, provenance)
            entries(16698, provenance)
            entries(16699, output)
            scoped(16700, provenance, proved: repeatedIdentity)
            scoped(16701, indices(["QuestionnaireResponse"]), proved: repeatedIdentity)
            entries(16702, allIndices)
            entries(16703, allIndices)
            scoped(16704, output, proved: concreteClaims)
            scoped(16705, indices(["DocumentReference"]), proved: exactClaimMode)
            scoped(16706, indices(["Device"]), proved: exactClaimMode)
            scoped(16707, indices(["QuestionnaireResponse"]), proved: exactClaimMode)
            scoped(16708, provenance, proved: exactClaimMode)
            scoped(16709, adapterOutput, proved: exactClaimMode)
            // The checked header and written collection token establish these type and cardinality rules.
            for id in [16783, 16786, 16787, 16788, 16789] {
                add(id, .verified)
            }
            let timestamp = root["timestamp"]?.string
            add(16790, timestamp == nil ? .unresolved : .verified)
            add(16792, .verified)
            add(16793, .verified)
            if case .exact = WrittenFHIRInstant.parse(timestamp) {
                add(16795, .verified)
            } else {
                add(16795, .unresolved)
            }
            entries(16834, allIndices)
            entries(16835, allIndices)
            // Checked entries are nonempty backbone elements, each with a resource and deterministic fullUrl.
            entries(Self.entryElementRule, allIndices)
            add(16839, .verified)
            for id in [16842, 16876, 16877, 16879, 16881, 16882, 16884] {
                entries(id, allIndices)
            }
            if profile.identity == GeneratedProfileValidation.exchangeEnvelopeIdentity,
               inventorySHA256 == GeneratedProfileValidation.exchangeEnvelopeCoverageSHA256 {
                let exactKeyInEveryEntry = entryKeys.count == allIndices.count
                let noLinks = entriesWithoutLinks.count == allIndices.count
                for (id, status) in [
                    (16850, .verified), (16851, exactKeyInEveryEntry ? .verified : .unresolved),
                    (16852, exactKeyInEveryEntry ? .verified : .unresolved),
                    (16853, entryHasOnlyKeyExtension.count == allIndices.count ? .verified : .unresolved),
                    (16855, exactKeyInEveryEntry ? .verified : .unresolved),
                    (16856, exactKeyInEveryEntry ? .verified : .unresolved),
                    (16858, exactKeyInEveryEntry ? .verified : .unresolved),
                    (16859, exactKeyInEveryEntry ? .verified : .unresolved),
                    (16869, noLinks ? .notApplicable : .unresolved),
                    (16870, noLinks ? .notApplicable : .unresolved),
                    (16872, noLinks ? .verified : .unresolved),
                    (16873, noLinks ? .verified : .unresolved),
                    (16874, .verified)
                ] as [(Int, Finding.Status)] {
                    if let fingerprint = GeneratedProfileValidation.exchangeEnvelopeFingerprints[id] {
                        findings.append(.init(rule: .init(id: id, fingerprint: fingerprint), status: status, entryIndices: allIndices))
                    }
                }
                findings.sort { $0.rule.id < $1.rule.id }
            }
            return findings
        }

        private func retractionFindings(_ checked: RetractionProfileInspection.Checked) -> [Finding] {
            // The exact original graph has already passed literal/typed entry identity,
            // lifecycle, contained-resource and direct resource-claim validation.
            var verified = [
                ("grove-exchange-full-url-1", allIndices),
                ("grove-retraction-bundle-provenance-1", allIndices),
                ("grove-exchange-contained-resource-1", allIndices)
            ]
            if entryKeys.count == allIndices.count, Set(entryKeys.values).count == allIndices.count {
                verified.append(("grove-exchange-entry-identity-1", allIndices))
            }
            if allIndices.allSatisfy(exactClaimMode.contains) {
                verified.append(("grove-retraction-direct-profile-1", allIndices))
            }
            return checked.evidence(verified: verified, entryIndices: [])?.findings ?? []
        }

        private func indices(_ types: [String]) -> [Int] {
            types.flatMap { indicesByType[$0] ?? [] }.sorted()
        }
    }
}

extension BundleRuleEvidence.Recorder {
    private static func retractionProvenance(
        index: Int,
        root: [String: LosslessJSONValue],
        checked: RetractionProfileInspection.Checked?,
        outcome: ProfileValidationResult.Outcome
    ) -> BundleRuleEvidence.ProvenanceEvidence {
        // These exact rules were checked by validateRetraction and validateProvenanceKey.
        // The logical targets never constitute verified live reference targets.
        var verified = [
            ("grove-retraction-lifecycle-coding-1", [index]),
            ("grove-lifecycle-source-entity-1", [index]),
            ("grove-retraction-no-record-version-1", [index])
        ]
        let exactTargetExtensions = hasExactRetractionTargetExtensions(root)
        if exactTargetExtensions {
            verified.append(("grove-retraction-target-1", [index]))
        }
        // The graph already validates the source-record role, count and absent type.
        // Attribute its literal equality only when the original target and identity pairs agree.
        if exactTargetExtensions, let target = root["target"]?.array?.first?.object,
           let roleURL = Canonicals.retractionTargetRole.value?.url.absoluteString,
           target["extension"]?.array?.contains(where: { item in
               item.object?["url"]?.string?.utf8.elementsEqual(roleURL.utf8) == true
                   && item.object?["valueCode"]?.string?.utf8.elementsEqual("source-record".utf8) == true
           }) == true,
           let targetID = target["identifier"]?.object,
           let sourceID = root["entity"]?.array?.first?.object?["what"]?.object?["identifier"]?.object,
           ["system", "value"].allSatisfy({ field in
               guard let target = targetID[field]?.string, let source = sourceID[field]?.string else {
                   return false
               }
               return target.utf8.elementsEqual(source.utf8)
           }) {
            verified.append(("grove-retraction-source-record-target-1", [index]))
        }
        return .init(
            entryIndex: index,
            profile: checked?.evidence(verified: verified, entryIndices: [index]),
            scopedValidation: outcome,
            supportsTargetInspection: false,
            targets: [],
            referenceObligations: checked?.catalog?.referenceObligations ?? []
        )
    }

    private static func hasExactRetractionTargetExtensions(_ root: [String: LosslessJSONValue]) -> Bool {
        guard let targets = root["target"]?.array, !targets.isEmpty,
              let roleURL = Canonicals.retractionTargetRole.value?.url.absoluteString,
              let nativeURL = Canonicals.retractionTargetNativeIdentifier.value?.url.absoluteString else {
            return false
        }
        return targets.allSatisfy { target in
            guard let extensions = target.object?["extension"]?.array else {
                return false
            }
            let urls = extensions.compactMap { $0.object?["url"]?.string }
            return urls.count == extensions.count
                && urls.filter { $0.utf8.elementsEqual(roleURL.utf8) }.count == 1
                && urls.filter { $0.utf8.elementsEqual(nativeURL.utf8) }.count <= 1
        }
    }

    private static func provenance(
        index: Int, root: [String: LosslessJSONValue], result: ProfileValidationResult, targets: [BundleRuleEvidence.Target]
    ) -> BundleRuleEvidence.ProvenanceEvidence {
        let canonical = singleClaim(root)
        let selected = canonical.flatMap(BundleRuleAttributionCatalog.profile(canonical:))
        // The exact transform, source entity and opaque value are checked by ExchangeGraph.
        // The written role also has to be the known required R4 code. This is membership only.
        let role = root["entity"]?.array?.first?.object?["role"]?.string
        let canAttribute = root["implicitRules"] == nil && root["_implicitRules"] == nil && root["modifierExtension"] == nil
        let profile = selected.map { selected in
            BundleRuleEvidence.Profile(
                identity: selected.identity,
                effectiveRuleCount: selected.effectiveRuleCount,
                effectiveReferenceCount: selected.effectiveReferenceCount,
                findings: [1478, 1479, 1694, 1770].compactMap { id in
                    let roleMember = role == "source" && GeneratedProvenanceValidation.entityRoleCodes.contains("source")
                    let verified = canAttribute && (id != 1694 || roleMember)
                    return finding(selected, id, verified ? .verified : .unresolved, [index])
                }
            )
        }
        return BundleRuleEvidence.ProvenanceEvidence(
            entryIndex: index,
            profile: profile,
            scopedValidation: result.outcome,
            supportsTargetInspection: canonical.map { GeneratedProvenanceValidation.observationTargets.keys.contains($0) } == true,
            targets: targets,
            referenceObligations: selected?.referenceObligations ?? []
        )
    }

    private static func singleClaim(_ root: [String: LosslessJSONValue]) -> String? {
        let claims = BundleWrittenEntryChecks.claims(in: root)
        guard claims.count == 1 else {
            return nil
        }
        return claims[0]
    }

    private static func finding(
        _ profile: BundleRuleAttributionCatalog.Profile, _ id: Int, _ status: BundleRuleEvidence.Finding.Status, _ indices: [Int]
    ) -> BundleRuleEvidence.Finding? {
        guard let fingerprint = profile.fingerprints[id] else {
            return nil
        }
        return BundleRuleEvidence.Finding(rule: ProfileRuleIdentity(id: id, fingerprint: fingerprint), status: status, entryIndices: indices)
    }
}
