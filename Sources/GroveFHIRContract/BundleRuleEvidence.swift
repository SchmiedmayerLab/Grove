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
        package var unverifiedReferenceCount: Int { effectiveReferenceCount }
        package var complete: Bool { false }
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
    package let provenances: [ProvenanceEvidence]
    package let uninspectedEntryIndices: [Int]
    package var complete: Bool { false }
}

extension BundleRuleEvidence {
    /// Receives observations from the normal profile traversal. The graph has already executed its
    /// structural checks and retained the original input; no independent graph validation is performed.
    struct Recorder {
        private let graph: ExchangeGraph
        private let profile: BundleRuleAttributionCatalog.Profile
        private let inventorySHA256: String
        private let root: [String: LosslessJSONValue]
        private let retraction: RetractionProfileInspection.Checked?
        private var indicesByType: [String: [Int]] = [:]
        private var allIndices: [Int] = []
        private var entryKeys: [Int: BundleWrittenEntryChecks.IdentifierPair] = [:]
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
            if let key = BundleWrittenEntryChecks.identifier(
                in: entry, url: "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-exchange-entry-key"
            ) {
                entryKeys[index] = key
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
            BundleRuleEvidence(
                bundleSHA256: Data(SHA256.hash(data: graph.json)),
                inventorySHA256: inventorySHA256,
                bundle: .init(
                    identity: profile.identity,
                    effectiveRuleCount: profile.effectiveRuleCount,
                    effectiveReferenceCount: profile.effectiveReferenceCount,
                    findings: bundleFindings()
                ),
                provenances: provenances,
                uninspectedEntryIndices: uninspected
            )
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
            // bdl-1 has no general ExchangeGraph check. Prove only complete physical absence.
            add(16686, root["total"] == nil && root["_total"] == nil ? .verified : .unresolved)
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
            entries(16834, allIndices)
            entries(16835, allIndices)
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
