//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
public import Foundation
import ModelsR4

/// The result of inspecting the original FHIR JSON against the native profile checks.
public struct ProfileValidationResult: Sendable, Equatable {
    public enum Outcome: Sendable, Equatable {
        case valid
        case invalid
        case indeterminate
    }
    public let outcome: Outcome
    public let diagnostics: [ProducerDiagnostic]
    init(errors: [ProducerDiagnostic], unresolved: [ProducerDiagnostic]) {
        outcome = !errors.isEmpty ? .invalid : unresolved.isEmpty ? .valid : .indeterminate
        diagnostics = errors + unresolved
    }
}
/// Native checks for ordinary scalar Observations in the Grove 0.10.0 candidate.
///
/// Unsupported profiles, terminology and datatype features require official validation.
public enum WearableProfileValidator {
    /// Whether the pinned profile lane has completed independent admission qualification.
    public static var admissionQualified: Bool { GeneratedProfileValidation.nativeAdmissionQualified }
    /// Validates a standalone Observation, retaining the original input for the caller to persist or submit.
    public static func validate(observationJSON: Data) -> ProfileValidationResult {
        validate(observationJSON: observationJSON, requiredCodeSets: [:])
    }
    /// Complete required code sets from the pinned snapshot closure, keyed by ValueSet canonical.
    /// Codes are stored as their exact UTF-8 bytes to preserve case-sensitive terminology identity.
    package static func validate(observationJSON: Data, requiredCodeSets: [String: Set<Data>]) -> ProfileValidationResult {
        do {
            try StrictJSONDocument.validate(observationJSON, rejectCanonicalAliases: true)
            let written = try LosslessJSONValue(parsing: observationJSON)
            guard case .object(let members) = written, let resourceType = members["resourceType"]?.string else {
                return invalid("profile.observation-json", "Observation", "FHIR JSON requires a resource object with resourceType")
            }
            guard resourceType == "Observation" else {
                return unresolved("profile.unsupported-resource", "Observation")
            }
            guard let observation = try? JSONDecoder().decode(Observation.self, from: observationJSON) else {
                // A model limitation (for example an unusually precise decimal) cannot establish FHIR invalidity.
                // Required base elements and the closed status binding are independently decidable from the original JSON.
                if members["code"] == nil || (members["status"] == nil && members["_status"] == nil) {
                    return invalid("profile.observation-required", "Observation", "R4 requires both code and status")
                }
                if let status = members["status"]?.string, !GeneratedProfileValidation.heartRate.statusCodes.contains(status) {
                    return invalid("profile.status-binding", "Observation.status", "The status must be in the required R4 value set")
                }
                return unresolved("profile.model-decode", "Observation")
            }
            return validate(observation, written: written, requiredCodeSets: requiredCodeSets)
        } catch let error as StrictJSONScanner.ScanError where error == .nestingLimit || error == .nonFiniteNumber {
            return unresolved("profile.json-limit", "Observation")
        } catch {
            return invalid("profile.observation-json", "Observation", "Cannot read the Observation as strict R4 JSON")
        }
    }
    /// Checks graph structure and then the Observation profiles against the same input bytes.
    ///
    /// A successful graph check alone does not establish full profile conformance of its supporting resources.
    public static func validate(graphJSON: Data, kind: ExchangeGraph.Kind) -> ProfileValidationResult {
        do {
            let graph = try ExchangeGraph(profileValidating: graphJSON, kind: kind)
            return validate(graph: graph)
        } catch {
            switch error {
            case .invalid(let failure):
                return ProfileValidationResult(errors: [failure.diagnostic], unresolved: [])
            case .parserLimit:
                return unresolved("profile.json-limit", "Bundle")
            case .model:
                return unresolved("profile.graph-model-decode", "Bundle")
            }
        }
    }
    /// Validates the already checked graph without projecting or re-encoding the resources.
    public static func validate(graph: ExchangeGraph) -> ProfileValidationResult {
        validate(graph: graph, requiredCodeSets: [:])
    }

    package static func validate(graph: ExchangeGraph, requiredCodeSets: [String: Set<Data>]) -> ProfileValidationResult {
        guard let bytes = try? LosslessJSONValue(parsing: graph.json), case .object(let root) = bytes,
              case .array(let rawEntries)? = root["entry"], let entries = graph.bundle.entry,
              entries.count == rawEntries.count
        else {
            return unresolved("profile.graph-coverage", "Bundle")
        }
        var errors: [ProducerDiagnostic] = []
        var pending = [
            diagnostic("profile.graph-coverage", "Bundle", "Full Bundle and supporting resource profiles require official validation")
        ]
        let references = ExchangeGraph.ReferenceResolutionContext(entries: entries)
        for (index, entry) in entries.enumerated() {
            guard case .observation(let observation)? = entry.resource, case .object(let rawEntry) = rawEntries[index],
                let written = rawEntry["resource"]
            else { continue }
            let result = validate(observation, written: written, requiredCodeSets: requiredCodeSets, references: references)
            let findings = result.diagnostics.map {
                let suffix = $0.location == "Observation" ? "" : "." + String($0.location.dropFirst("Observation.".count))
                return diagnostic($0.code, "Bundle.entry[\(index)].resource" + suffix, $0.reason)
            }
            if result.outcome == .invalid { errors += findings } else if result.outcome == .indeterminate { pending += findings }
        }
        return ProfileValidationResult(errors: errors, unresolved: pending)
    }
    /// A record's canonical Bundle is processed through the same graph validation path.
    public static func validate(record: ExchangeRecord) -> ProfileValidationResult {
        validate(graphJSON: record.json, kind: record.kind.graphKind)
    }

    private static func validate(
        _ observation: Observation,
        written: LosslessJSONValue,
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext? = nil
    ) -> ProfileValidationResult {
        guard let root = written.object, let (profile, adapter) = ScalarObservationProfileValidation.claim(in: root) else {
            return ProfileValidationResult(
                errors: [],
                unresolved: [diagnostic("profile.unsupported-claim", "Observation.meta.profile", "This feature requires official validation")]
            )
        }
        var validation = ScalarObservationProfileValidation(profile: profile, requiredCodeSets: requiredCodeSets, references: references)
        validation.validate(observation, root: root, adapter: adapter)
        return ProfileValidationResult(errors: validation.errors, unresolved: validation.unresolved)
    }

    static func diagnostic(_ code: String, _ location: String, _ reason: String) -> ProducerDiagnostic {
        ProducerDiagnostic(code: code, reason: reason, location: location)
    }

    private static func unresolved(_ code: String, _ location: String) -> ProfileValidationResult {
        ProfileValidationResult(errors: [], unresolved: [diagnostic(code, location, "Profile is outside native coverage")])
    }

    private static func invalid(_ code: String, _ location: String, _ reason: String) -> ProfileValidationResult {
        ProfileValidationResult(errors: [diagnostic(code, location, reason)], unresolved: [])
    }
}
