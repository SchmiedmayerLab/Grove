//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
import Foundation
import ModelsR4

/// Scoped profile results for the original entries of one checked graph. An edge can request a
/// result before the normal entry iteration reaches its target. Results are evaluated once,
/// including their target obligations, and emitted in original entry order by the caller.
final class GraphTargetProfileProofs {
    private let kind: ExchangeGraph.Kind
    private let rawEntries: [LosslessJSONValue]
    private let entries: [BundleEntry]
    private let requiredCodeSets: [String: Set<Data>]
    private let references: ExchangeGraph.ReferenceResolutionContext
    private var results: [Int: ProfileValidationResult] = [:]
    private var deviceEvidence: [Int: DeviceProfileValidation.Evidence] = [:]
    private var evaluating: Set<Int> = []
    private let recordingTargets: Bool
    private(set) var provenanceTargets: [Int: [BundleRuleEvidence.Target]] = [:]

    init(
        graph: ExchangeGraph,
        rawEntries: [LosslessJSONValue],
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext,
        recordingTargets: Bool = false
    ) {
        self.kind = graph.kind
        self.rawEntries = rawEntries
        self.entries = graph.bundle.entry ?? []
        self.requiredCodeSets = requiredCodeSets
        self.references = references
        self.recordingTargets = recordingTargets
    }

    /// A declared claim selects the scoped checks; only a completed target check supplies evidence.
    /// Unknown claims, external references and incomplete target results never establish this edge.
    func establishes(
        literal: String?, written: String?, type: ResourceType, profiles: [String]
    ) -> Bool {
        target(literal: literal, written: written, type: type, profiles: profiles, location: "").status == .verified
    }

    func target(
        literal: String?, written: String?, type: ResourceType, profiles: [String], location: String
    ) -> BundleRuleEvidence.Target {
        func finding(_ status: BundleRuleEvidence.Target.Status, at index: Int? = nil) -> BundleRuleEvidence.Target {
            .init(location: location, expectedProfiles: profiles, entryIndex: index, status: status)
        }
        guard let literal, let written else {
            return finding(.missing)
        }
        guard literal.utf8.elementsEqual(written.utf8) else {
            return finding(.mismatched)
        }
        guard let index = references.entryIndex(for: literal) else {
            return finding(references.resource(for: literal) == nil ? .missing : .ambiguous)
        }
        guard let resource = originalResource(at: index)?.object,
              let targetURL = rawEntries[index].object?["fullUrl"]?.string,
              literal.utf8.elementsEqual(targetURL.utf8) else {
            return finding(.mismatched, at: index)
        }
        guard resource["resourceType"]?.string == type.rawValue,
              let claims = resource["meta"]?.object?["profile"]?.array,
              !claims.isEmpty, claims.allSatisfy({ $0.string != nil }) else {
            return finding(.unsupported, at: index)
        }
        // A supported, successfully inspected Observation also supplies its scoped base checks.
        let baseObservation = type == .observation && profiles == ["http://hl7.org/fhir/StructureDefinition/Observation"]
        guard baseObservation || claims.contains(where: { claim in
            profiles.contains { claim.string?.utf8.elementsEqual($0.utf8) == true }
        }) else {
            return finding(.mismatched, at: index)
        }
        let result = result(at: index)
        switch result?.outcome {
        case .invalid:
            return finding(.invalid, at: index)
        case .valid:
            if type == .device {
                let established = profiles.contains { deviceEvidence[index]?.establishes(profile: $0) == true }
                return finding(established ? .verified : .unresolved, at: index)
            }
            return finding(type == .observation ? .verified : .unsupported, at: index)
        default:
            let unsupported = result?.diagnostics.contains { $0.code == "profile.unsupported-claim" || $0.code == "profile.device-claim" } == true
            return finding(unsupported ? .unsupported : .unresolved, at: index)
        }
    }

    func result(at index: Int) -> ProfileValidationResult? {
        if let result = results[index] {
            return result
        }
        guard entries.indices.contains(index), evaluating.insert(index).inserted else {
            return nil
        }
        defer { evaluating.remove(index) }
        guard let written = originalResource(at: index) else {
            let result = ProfileValidationResult(
                errors: [],
                unresolved: [
                    WearableProfileValidator.diagnostic("profile.target-entry-identity", "Resource", "Original entry identity is unavailable")
                ]
            )
            results[index] = result
            return result
        }
        let result: ProfileValidationResult
        switch entries[index].resource {
        case .observation(let observation):
            result = WearableProfileValidator.validate(
                observation,
                written: written,
                requiredCodeSets: requiredCodeSets,
                references: references,
                targetProofs: self
            )
        case .device:
            let evidence = DeviceProfileValidation.evaluate(
                written,
                references: references,
                parentConforms: { literal, profile in
                    self.establishes(literal: literal, written: literal, type: .device, profiles: [profile])
                }
            )
            deviceEvidence[index] = evidence
            result = evidence.result
        case .provenance(let provenance) where kind == .active:
            result = ConversionProvenanceValidation.validate(
                provenance,
                written: written,
                references: references,
                targetProofs: self,
                recordTarget: targetRecorder(at: index)
            )
        default:
            return nil
        }
        results[index] = result
        return result
    }

    private func targetRecorder(at index: Int) -> ((BundleRuleEvidence.Target) -> Void)? {
        guard recordingTargets else {
            return nil
        }
        return { target in
            self.provenanceTargets[index, default: []].append(target)
        }
    }

    private func originalResource(at index: Int) -> LosslessJSONValue? {
        guard entries.indices.contains(index), rawEntries.indices.contains(index),
              let fullURL = entries[index].fullUrl?.value?.url.absoluteString,
              references.entryIndex(for: fullURL) == index,
              let entry = rawEntries[index].object, let writtenURL = entry["fullUrl"]?.string,
              fullURL.utf8.elementsEqual(writtenURL.utf8),
              let resource = entry["resource"], let type = entries[index].resource?.resourceType,
              resource.object?["resourceType"]?.string?.utf8.elementsEqual(type.utf8) == true
        else {
            return nil
        }
        return resource
    }
}
