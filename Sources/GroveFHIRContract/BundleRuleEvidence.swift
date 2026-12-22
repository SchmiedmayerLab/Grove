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
import ModelsR4

/// Scoped evidence for an already checked Bundle and its original received bytes.
package struct BundleRuleEvidence: Equatable, Sendable {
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
            identity: [String],
            effectiveRuleCount: Int,
            effectiveReferenceCount: Int,
            findings: [Finding],
            inapplicableReferences: [ReferenceObligation.Reference] = [],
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

    package let bundleSHA256: Data
    package let inventorySHA256: String
    package let bundle: Profile
    /// Scoped generated witnesses retain the original occurrence paths and their unresolved rules.
    package let bundleStructure: StructuralProfileEvidence?
    package let bundleRequiredBindings: RequiredBindingProfileEvidence?
    package let activeEnvelopeCoverage: EnvelopeCoverage?
    package let entryKeyStructures: [EntryKeyStructure]
    package let hostDeviceIdentifierCopies: [Profile]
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
        private var closedEntryCount = 0
        private var entryKeyStructures: [EntryKeyStructure] = []
        private var entriesWithoutLinks: Set<Int> = []
        private var repeatedIdentity: Set<Int> = []
        private var concreteClaims: Set<Int> = []
        private var exactClaimMode: Set<Int> = []
        private var provenances: [ProvenanceEvidence] = []
        private var uninspected: [Int] = []

        private var hasExactActiveEnvelope: Bool {
            graph.kind == .active && profile.identity == GeneratedProfileValidation.exchangeEnvelopeIdentity
                && inventorySHA256 == GeneratedProfileValidation.exchangeEnvelopeCoverageSHA256
        }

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
                    provenances.append(Self.provenance(
                        index: index,
                        context: (.object(entry), root["_entry"] == nil && !StructuralRuleEvaluator.hasUnprovedModifierContext(root)),
                        root: resource,
                        result: result,
                        targets: targets,
                        typed: graph.bundle.entry?[index].resource?.get() as? ModelsR4.Provenance
                    ))
                }
            }
        }

        private mutating func inspectWrittenEntry(
            _ entry: [String: LosslessJSONValue], resource: [String: LosslessJSONValue], type: String, index: Int
        ) {
            if GeneratedProfileValidation.exchangeEntryKeyRoleType.binding != nil,
               entry.count == 3, entry["extension"] != nil, entry["fullUrl"] != nil {
                closedEntryCount += 1
            }
            if entry["link"] == nil, entry["_link"] == nil {
                entriesWithoutLinks.insert(index)
            }
            if let occurrence = BundleWrittenEntryChecks.occurrence(in: entry, url: BundleWrittenEntryChecks.entryKeyURL),
               let key = occurrence.identifier {
                entryKeys[index] = key
                if hasExactActiveEnvelope, !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
                   let evidence = BundleWrittenEntryChecks.entryKeyStructure(
                    in: entry, occurrence: occurrence, inBundleEntry: root["_entry"] == nil
                   ) {
                    entryKeyStructures.append(.init(
                        entryIndex: index,
                        extensionIndex: evidence.offset,
                        structure: evidence.structure,
                        inapplicableReferences: evidence.inapplicableReferences,
                        verifiedReferences: evidence.verifiedReferences
                    ))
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
                if let repeatedURL, BundleWrittenEntryChecks.occurrence(in: resource, url: repeatedURL)?.identifier == key {
                    repeatedIdentity.insert(index)
                }
            }
            inspectProfileClaims(in: resource, type: type, index: index)
        }

        private mutating func inspectProfileClaims(in resource: [String: LosslessJSONValue], type: String, index: Int) {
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
            let profileEvidence = Profile(
                identity: profile.identity,
                effectiveRuleCount: profile.effectiveRuleCount,
                effectiveReferenceCount: profile.effectiveReferenceCount,
                findings: findings,
                inapplicableReferences: inapplicableReferences(),
                verifiedReferences: verifiedReferences(findings)
            )
            let structure = bundleStructure(written, findings: findings)
            let bindings = hasExactActiveEnvelope ? RequiredBindingEvaluator.evaluate(written, profileIdentity: profile.identity) : nil
            let coverage: EnvelopeCoverage? = if let structure, let bindings, StructuralRuleEvaluator.modifierContextIsKnown(written) {
                BundleRuleEvidence.reconcileActiveEnvelope(profile: profileEvidence, structure: structure, bindings: bindings)
            } else {
                nil
            }
            return BundleRuleEvidence(
                bundleSHA256: Data(SHA256.hash(data: graph.json)),
                inventorySHA256: inventorySHA256,
                bundle: profileEvidence,
                bundleStructure: structure,
                bundleRequiredBindings: bindings,
                activeEnvelopeCoverage: coverage,
                entryKeyStructures: entryKeyStructures,
                hostDeviceIdentifierCopies: BundleWrittenEntryChecks.hostDeviceIdentifierCopies(
                    in: root,
                    graph: graph,
                    envelope: hasExactActiveEnvelope ? profile.identity[1] : nil,
                    indices: indicesByType["Device", default: []]
                ),
                provenances: provenances,
                uninspectedEntryIndices: uninspected
            )
        }

        private func bundleStructure(_ written: LosslessJSONValue, findings: [Finding]) -> StructuralProfileEvidence? {
            guard hasExactActiveEnvelope,
                  let structure = StructuralRuleEvaluator.evaluate(written, profileIdentity: profile.identity) else {
                return nil
            }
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
                  StructuralRuleEvaluator.modifierContextIsKnown(written) else {
                return structure
            }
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

        private func verifiedReferences(_ findings: [Finding]) -> [ReferenceObligation.Reference] {
            guard hasExactActiveEnvelope else {
                return []
            }
            let checkedEntryURLs = (graph.bundle.entry ?? []).map { $0.fullUrl?.value?.url.absoluteString }
            let primitiveChecks = GeneratedProfileValidation.exchangePrimitiveReferences
            let primitiveReferences = primitiveChecks
                .filter { $0.established(in: root, findings: findings, checkedEntryURLs: checkedEntryURLs) }.map(\.reference)
            var references = primitiveReferences
            if findings.contains(where: { $0.rule.id == 16721 && $0.status == .verified }),
               BundleWrittenEntryChecks.hasProfileOnlyMeta(in: root, canonical: profile.identity[1]) {
                references.append(GeneratedProfileValidation.exchangeProfileOnlyMetaReference)
            }
            if let checkedTypes = graph.bundle.entry?.map({ $0.resource?.resourceType }),
               BundleWrittenEntryChecks.hasBaseResourceFields(in: root, checkedTypes: checkedTypes) {
                references.append(GeneratedProfileValidation.exchangeEntryBaseResourceReference)
            }
            if let closure = GeneratedProfileValidation.exchangeEntryKeyRoleType.binding?.envelope,
               findings.contains(where: { $0.rule == closure.rule && $0.status == .verified }) {
                references += closure.references
                if closedEntryCount == allIndices.count {
                    // Each original entry has a proved extension and no additional BackboneElement fields.
                    references.append(closure.backbone)
                    // A closed collection has neither request, response, search nor total, and the
                    // checked exchange graph already established unique original fullUrls.
                    let members: Set<String> = ["resourceType", "meta", "type", "timestamp", "entry"]
                    if Set(root.keys) == members,
                       !primitiveChecks.isEmpty, primitiveReferences.count == primitiveChecks.count,
                       findings.contains(where: { $0.rule.id == 16696 && $0.status == .verified }),
                       references.contains(GeneratedProfileValidation.exchangeProfileOnlyMetaReference),
                       references.contains(GeneratedProfileValidation.exchangeEntryBaseResourceReference) {
                        references.append(closure.bundleBase)
                    }
                }
            }
            return references.sorted { $0.id < $1.id }
        }
    }
}

extension BundleRuleEvidence.Recorder {
    private typealias Finding = BundleRuleEvidence.Finding

    static func finding(
        _ profile: BundleRuleAttributionCatalog.Profile, _ id: Int, _ status: BundleRuleEvidence.Finding.Status, _ indices: [Int]
    ) -> BundleRuleEvidence.Finding? {
        guard let fingerprint = profile.fingerprints[id] else {
            return nil
        }
        return BundleRuleEvidence.Finding(rule: ProfileRuleIdentity(id: id, fingerprint: fingerprint), status: status, entryIndices: indices)
    }

    private func inapplicableReferences() -> [BundleRuleEvidence.ReferenceObligation.Reference] {
        guard hasExactActiveEnvelope else {
            return []
        }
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
        recordBundleStructure(add: { add($0, $1) }, entries: { entries($0, allIndices) })
        if profile.identity == GeneratedProfileValidation.exchangeEnvelopeIdentity,
           inventorySHA256 == GeneratedProfileValidation.exchangeEnvelopeCoverageSHA256 {
            findings += exactEnvelopeFindings()
            findings += BundleRuleEvidence.bundleRuleAbsences(in: root, entryIndices: allIndices)
            findings.sort { $0.rule.id < $1.rule.id }
        }
        return findings
    }

    private func recordBundleStructure(add: (Int, Finding.Status) -> Void, entries: (Int) -> Void) {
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
        entries(16834)
        entries(16835)
        // Checked entries are nonempty backbone elements, each with a resource and deterministic fullUrl.
        entries(Self.entryElementRule)
        add(16839, .verified)
        for id in [16842, 16876, 16877, 16879, 16881, 16882, 16884] {
            entries(id)
        }
    }

    private func exactEnvelopeFindings() -> [Finding] {
        var findings: [Finding] = []
        // A checked root Bundle has one occurrence, which satisfies min = 0 and max = *.
        for id in [16711, 16712] {
            if let fingerprint = GeneratedProfileValidation.exchangeEnvelopeFingerprints[id] {
                findings.append(.init(rule: .init(id: id, fingerprint: fingerprint), status: .verified, entryIndices: []))
            }
        }
        // Selecting the envelope required a claim from the original Meta object.
        // The checked graph also has a typed Meta. Nested Meta rules need separate evidence.
        if root["_meta"] == nil, graph.bundle.meta != nil,
           let fingerprint = GeneratedProfileValidation.exchangeEnvelopeFingerprints[16721] {
            findings.append(.init(rule: .init(id: 16721, fingerprint: fingerprint), status: .verified, entryIndices: []))
        }
        if let closure = GeneratedProfileValidation.exchangeEntryKeyRoleType.binding?.envelope,
           !allIndices.isEmpty, entryHasOnlyKeyExtension.count == allIndices.count,
           entryKeyStructures.map(\.entryIndex) == allIndices, entryKeyStructures.allSatisfy(closure.covers) {
            findings.append(.init(rule: closure.rule, status: .verified, entryIndices: allIndices))
        }
        return findings + BundleRuleEvidence.exactEntryFindings(
            entryIndices: allIndices,
            exactKeyInEveryEntry: entryKeys.count == allIndices.count,
            onlyKeyExtensionInEveryEntry: entryHasOnlyKeyExtension.count == allIndices.count,
            noLinks: entriesWithoutLinks.count == allIndices.count,
            hasTypeExtension: root["_type"] != nil
        )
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
