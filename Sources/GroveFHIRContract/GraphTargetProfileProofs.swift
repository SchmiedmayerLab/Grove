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

    init(
        graph: ExchangeGraph,
        rawEntries: [LosslessJSONValue],
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext
    ) {
        self.kind = graph.kind
        self.rawEntries = rawEntries
        self.entries = graph.bundle.entry ?? []
        self.requiredCodeSets = requiredCodeSets
        self.references = references
    }

    /// A declared claim selects the scoped checks; only a completed target check supplies evidence.
    /// Unknown claims, external references and incomplete target results never establish this edge.
    func establishes(
        literal: String?, written: String?, type: ResourceType, profiles: [String]
    ) -> Bool {
        guard let literal, let written, literal.utf8.elementsEqual(written.utf8),
              let index = references.entryIndex(for: literal),
              let resource = originalResource(at: index)?.object,
              let targetURL = rawEntries[index].object?["fullUrl"]?.string,
              literal.utf8.elementsEqual(targetURL.utf8),
              resource["resourceType"]?.string == type.rawValue,
              let claims = resource["meta"]?.object?["profile"]?.array,
              !claims.isEmpty,
              claims.allSatisfy({ $0.string != nil })
        else {
            return false
        }
        // A supported, successfully inspected Observation also supplies its scoped base checks.
        let baseObservation = type == .observation && profiles == ["http://hl7.org/fhir/StructureDefinition/Observation"]
        guard baseObservation || claims.contains(where: { claim in
            profiles.contains { claim.string?.utf8.elementsEqual($0.utf8) == true }
        }) else {
            return false
        }
        guard result(at: index)?.outcome == .valid else {
            return false
        }
        if type == .device {
            return profiles.contains { deviceEvidence[index]?.establishes(profile: $0) == true }
        }
        return type == .observation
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
                targetProofs: self
            )
        default:
            return nil
        }
        results[index] = result
        return result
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
