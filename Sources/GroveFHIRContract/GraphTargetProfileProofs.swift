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
    private let retractionProfiles: Bool
    private(set) var retractionEvidence: [Int: RetractionProfileInspection.Checked] = [:]
    private var inspectedResults: [Int: ProfileValidationResult] = [:]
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
        recordingTargets: Bool = false,
        retractionProfiles: Bool = false
    ) {
        self.retractionProfiles = retractionProfiles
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

extension GraphTargetProfileProofs {
    /// Opt-in throwing entry for the future clinical caller. Existing wearable callers retain their original path.
    func inspectedResult(at index: Int) throws -> ProfileValidationResult? {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let inspected = try inspectEntry(at: index)
        try _Concurrency.Task<Never, Never>.checkCancellation()
        return inspected
    }

    private func inspectEntry(at index: Int) throws -> ProfileValidationResult? {
        if retractionProfiles, kind == .retraction, entries.indices.contains(index), case .provenance = entries[index].resource {
            if let cached = inspectedResults[index] {
                return cached
            }
            guard let written = originalResource(at: index) else {
                return result(at: index)
            }
            let checked = try RetractionProfileInspection.inspect(written, type: "Provenance")
            try _Concurrency.Task<Never, Never>.checkCancellation()
            retractionEvidence[index] = checked
            inspectedResults[index] = checked.result
            return checked.result
        }
        return result(at: index)
    }
}

extension GraphTargetProfileProofs {
    func inspectActiveConversion(at index: Int) throws -> ProfileValidationResult? {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        guard kind == .active, entries.indices.contains(index), case .provenance(let provenance) = entries[index].resource,
              let written = originalResource(at: index) else {
            return nil
        }
        guard StructuralRuleEvaluator.modifierContextIsKnown(rawEntries[index]) else {
            return .init(errors: [], unresolved: [
                WearableProfileValidator.diagnostic("profile.unsupported-claim", "Provenance", "Original entry modifier context is unsupported")
            ])
        }
        let aligned = written.object?["target"]?.array?.count == provenance.target.count
        return try ActiveConversionInspection.inspect(written) { position, literal in
            guard aligned, provenance.target.indices.contains(position),
                  let typed = provenance.target[position].reference?.value?.string, typed.utf8.elementsEqual(literal.utf8),
                  let target = self.references.entryIndex(for: literal), let resource = self.originalResource(at: target)?.object,
                  let url = self.rawEntries[target].object?["fullUrl"]?.string, url.utf8.elementsEqual(literal.utf8),
                  StructuralRuleEvaluator.modifierContextIsKnown(self.rawEntries[target]),
                  let kind = resource["resourceType"]?.string else {
                return nil
            }
            if let meta = resource["meta"] {
                guard let fields = meta.object, !StructuralRuleEvaluator.hasUnprovedModifierContext(fields),
                      (fields["profile"]?.array?.count ?? 0) <= 16 else {
                    return nil
                }
            }
            return (kind, BundleWrittenEntryChecks.claims(in: resource))
        }
    }
}
