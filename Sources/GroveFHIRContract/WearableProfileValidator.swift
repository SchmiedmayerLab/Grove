//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
public import Foundation
import ModelsR4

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
        validate(observationJSON: observationJSON, requiredCodeSets: requiredCodeSets, recordHeartRateEvidence: nil)
    }

    package static func validateWithHeartRateRuleEvidence(
        observationJSON: Data, requiredCodeSets: [String: Set<Data>]
    ) -> (result: ProfileValidationResult, evidence: HeartRateRuleEvidence?) {
        var evidence: HeartRateRuleEvidence?
        let result = validate(
            observationJSON: observationJSON,
            requiredCodeSets: requiredCodeSets,
            recordHeartRateEvidence: { evidence = $0 }
        )
        return (result, evidence)
    }

    package static func validateWithStructuralRuleEvidence(
        observationJSON: Data, requiredCodeSets: [String: Set<Data>]
    ) -> (result: ProfileValidationResult, evidence: StructuralObservationEvidence?) {
        var evidence: StructuralObservationEvidence?
        let result = validate(
            observationJSON: observationJSON,
            requiredCodeSets: requiredCodeSets,
            recordHeartRateEvidence: nil,
            recordStructuralEvidence: { evidence = $0 }
        )
        return (result, evidence)
    }

    private static func validate(
        observationJSON: Data,
        requiredCodeSets: [String: Set<Data>],
        recordHeartRateEvidence: ((HeartRateRuleEvidence) -> Void)?,
        recordStructuralEvidence: ((StructuralObservationEvidence) -> Void)? = nil
    ) -> ProfileValidationResult {
        do {
            try StrictJSONDocument.validate(observationJSON, rejectCanonicalAliases: true)
            let written = try LosslessJSONValue(parsing: observationJSON)
            guard case .object(let members) = written, let resourceType = members["resourceType"]?.string else {
                return invalid("profile.observation-json", "Observation", "FHIR JSON requires a resource object with resourceType")
            }
            guard resourceType == "Observation" else {
                return unresolved("profile.unsupported-resource", "Observation")
            }
            if let recordStructuralEvidence, let evidence = StructuralRuleEvaluator.scalarEvidence(written, original: observationJSON) {
                recordStructuralEvidence(evidence)
            }
            guard let observation = try? JSONDecoder().decode(Observation.self, from: observationJSON) else {
                // A model limitation (for example an unusually precise decimal) cannot establish FHIR invalidity.
                // Required base elements and the closed status binding are independently decidable from the original JSON.
                var errors: [ProducerDiagnostic] = []
                var pending: [ProducerDiagnostic] = []
                if members["code"] == nil || (members["status"] == nil && members["_status"] == nil) {
                    errors.append(diagnostic("profile.observation-required", "Observation", "R4 requires both code and status"))
                } else if let status = members["status"]?.string, !GeneratedProfileValidation.heartRate.statusCodes.contains(status) {
                    errors.append(diagnostic("profile.status-binding", "Observation.status", "The status must be in the required R4 value set"))
                } else {
                    errors = writtenPeriodDiagnostics(members, active: false)
                    pending = [diagnostic("profile.model-decode", "Observation", "Profile is outside native coverage")]
                }
                errors += writtenHeartRateDiagnostics(written, existing: errors)
                return ProfileValidationResult(errors: errors, unresolved: pending)
            }
            return validate(
                observation,
                written: written,
                requiredCodeSets: requiredCodeSets,
                evidenceBytes: recordHeartRateEvidence == nil ? nil : observationJSON,
                recordHeartRateEvidence: recordHeartRateEvidence
            )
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
            return try ExchangeGraph.inspectReceivedProfiles(json: graphJSON, kind: kind)
        } catch {
            switch error {
            case .invalid(let failure):
                return ProfileValidationResult(errors: [failure.diagnostic], unresolved: [])
            case .parserLimit:
                return unresolved("profile.json-limit", "Bundle")
            case .model:
                return modelFailure(graphJSON, kind: kind)
            }
        }
    }
    /// Validates the already checked graph without projecting or re-encoding the resources.
    public static func validate(graph: ExchangeGraph) -> ProfileValidationResult {
        validate(graph: graph, requiredCodeSets: [:])
    }

    package static func validate(graph: ExchangeGraph, requiredCodeSets: [String: Set<Data>]) -> ProfileValidationResult {
        validate(graph: graph, original: try? LosslessJSONValue(parsing: graph.json), requiredCodeSets: requiredCodeSets)
    }

    /// Scoped Bundle attribution for the checked graph. A missing evidence value leaves the ordinary fallback intact.
    package static func validateWithBundleRuleEvidence(
        graph: ExchangeGraph, requiredCodeSets: [String: Set<Data>] = [:]
    ) -> (result: ProfileValidationResult, evidence: BundleRuleEvidence?) {
        var evidence: BundleRuleEvidence?
        let result = evaluateGraph(
            graph: graph,
            original: try? LosslessJSONValue(parsing: graph.json),
            requiredCodeSets: requiredCodeSets,
            recordBundleEvidence: { evidence = $0 }
        )
        return (result, evidence)
    }

    static func validate(
        graph: ExchangeGraph,
        original: LosslessJSONValue?,
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext? = nil
    ) -> ProfileValidationResult {
        evaluateGraph(graph: graph, original: original, requiredCodeSets: requiredCodeSets, references: references)
    }

    private static func evaluateGraph(
        graph: ExchangeGraph,
        original: LosslessJSONValue?,
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext? = nil,
        recordBundleEvidence: ((BundleRuleEvidence) -> Void)? = nil
    ) -> ProfileValidationResult {
        evaluateGraph(
            graph: graph,
            original: original,
            requiredCodeSets: requiredCodeSets,
            references: references,
            recordBundleEvidence: recordBundleEvidence,
            clinical: nil,
            inspect: { $0.result(at: $1) }
        )
    }

    static func indexed(_ result: ProfileValidationResult, at index: Int) -> [ProducerDiagnostic] {
        result.diagnostics.map { finding in
            let suffix = finding.location.firstIndex(of: ".").map { String(finding.location[$0...]) } ?? ""
            return diagnostic(finding.code, "Bundle.entry[\(index)].resource" + suffix, finding.reason)
        }
    }

    static func collectionTotalDiagnostic(_ root: [String: LosslessJSONValue]) -> ProducerDiagnostic? {
        // ExchangeGraph has already established a collection. A primitive metadata-only total remains unproved.
        guard case .number? = root["total"], !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
            return nil
        }
        return diagnostic("bdl-1", "Bundle.total", "A FHIR collection Bundle cannot contain a total")
    }

    /// A model decode failure can still leave independently decidable written profile obligations.
    /// The unavailable graph verdict always remains unresolved.
    private static func modelFailure(_ json: Data, kind: ExchangeGraph.Kind) -> ProfileValidationResult {
        let fallback = diagnostic("profile.graph-model-decode", "Bundle", "The graph model could not be established")
        guard let root = try? LosslessJSONValue(parsing: json), let members = root.object,
              let entries = members["entry"]?.array else {
            return ProfileValidationResult(errors: [], unresolved: [fallback])
        }
        var errors = kind == .retraction ? RetractionProfileInspection.modelFailures(root, entries: entries) : []
        var pending = [fallback]
        let checkedEntryKeyContext = members["resourceType"]?.string == "Bundle"
            && !StructuralRuleEvaluator.hasUnprovedModifierContext(members)
            && BundleWrittenEntryChecks.claims(in: members) == ExchangeGraph.canonicalStrings([kind.profile])
        for (index, entry) in entries.enumerated() {
            if checkedEntryKeyContext, let failure = BundleWrittenEntryChecks.entryKeyFailure(entry, at: index) {
                errors.append(failure)
            }
            guard let written = entry.object?["resource"], let resource = written.object else { continue }
            if resource["resourceType"]?.string == "Device" {
                let result = DeviceProfileValidation.validate(written, references: nil)
                if result.outcome == .invalid { errors += indexed(result, at: index) } else { pending += indexed(result, at: index) }
            } else if kind == .active, let result = StudyProfileInspection.inspectUnprofiledContext(written) {
                if result.outcome == .invalid { errors += indexed(result, at: index) } else { pending += indexed(result, at: index) }
            } else {
                var findings = writtenPeriodDiagnostics(resource, active: kind == .active)
                findings += writtenHeartRateDiagnostics(written, existing: findings)
                errors += indexed(ProfileValidationResult(errors: findings, unresolved: []), at: index)
            }
        }
        return ProfileValidationResult(errors: errors, unresolved: pending)
    }

    /// The signed source-period policy applies even when a full bound cannot be represented by ModelsR4.
    private static func writtenPeriodDiagnostics(_ root: [String: LosslessJSONValue], active: Bool) -> [ProducerDiagnostic] {
        guard let claims = root["meta"]?.object?["profile"]?.array,
              claims.allSatisfy({ $0.string?.utf8.allSatisfy { $0 < 128 } == true }) else {
            return []
        }
        if root["resourceType"]?.string == "Observation", let (profile, _) = ScalarObservationProfile.claim(in: root) {
            return WrittenFHIRPeriod(root["effectivePeriod"]).diagnostics(
                strict: profile.facts.constraintKeys.contains("grove-step-count-period-1"),
                location: "Observation.effectivePeriod"
            )
        }
        if active, root["resourceType"]?.string == "Provenance", claims.count == 1, let claim = claims.first?.string,
           GeneratedProvenanceValidation.observationTargets.keys.contains(claim) {
            return WrittenFHIRPeriod(root["occurredPeriod"]).diagnostics(strict: false, location: "Provenance.occurredPeriod")
        }
        return []
    }

    /// A record's canonical Bundle is processed through the same graph validation path.
    public static func validate(record: ExchangeRecord) -> ProfileValidationResult {
        validate(graphJSON: record.json, kind: record.kind.graphKind)
    }

    static func validate(
        _ observation: Observation,
        written: LosslessJSONValue,
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext? = nil,
        targetProofs: GraphTargetProfileProofs? = nil,
        evidenceBytes: Data? = nil,
        recordHeartRateEvidence: ((HeartRateRuleEvidence) -> Void)? = nil
    ) -> ProfileValidationResult {
        guard let root = written.object, let (profile, adapter) = ScalarObservationProfile.claim(in: root) else {
            return ProfileValidationResult(
                errors: [],
                unresolved: [diagnostic("profile.unsupported-claim", "Observation.meta.profile", "This feature requires official validation")]
            )
        }
        var validation = ScalarObservationProfileValidation(
            profile: profile, requiredCodeSets: requiredCodeSets, references: references, targetProofs: targetProofs
        )
        if profile.isHeartRate, !StructuralRuleEvaluator.hasUnprovedModifierContext(root) {
            validation.ruleEvidence = .init(detailed: evidenceBytes != nil)
        }
        validation.validate(observation, root: root, adapter: adapter)
        if let evidenceBytes, let recordHeartRateEvidence, let recorder = validation.ruleEvidence {
            recordHeartRateEvidence(recorder.result(original: evidenceBytes, adapter: adapter))
        }
        var errors = validation.errors
        if profile.isHeartRate {
            var remaining = 4096
            let admission = HeartRateAdmission.evaluate(
                written: written, adapter: adapter, typed: validation.ruleEvidence?.admissionChecks, remaining: &remaining
            )
            errors += admission.diagnostics(after: errors)
        }
        return ProfileValidationResult(errors: errors, unresolved: validation.unresolved)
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

extension WearableProfileValidator {
    private static func writtenHeartRateDiagnostics(_ written: LosslessJSONValue, existing: [ProducerDiagnostic]) -> [ProducerDiagnostic] {
        guard let root = written.object, let (profile, adapter) = ScalarObservationProfile.claim(in: root), profile.isHeartRate else {
            return []
        }
        var remaining = 4096
        return HeartRateAdmission.evaluate(written: written, adapter: adapter, typed: nil, remaining: &remaining).diagnostics(after: existing)
    }
}

extension WearableProfileValidator {
    /// The opt-in clinical route shares the original graph iteration and propagates cancellation.
    static func inspectClinicalGraph(
        graph: ExchangeGraph,
        original: LosslessJSONValue,
        references: ExchangeGraph.ReferenceResolutionContext,
        clinical: ClinicalInspection
    ) throws -> ProfileValidationResult {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let result = try evaluateGraph(
            graph: graph,
            original: original,
            requiredCodeSets: [:],
            references: references,
            recordBundleEvidence: nil,
            clinical: clinical,
            inspect: { try $0.inspectedResult(at: $1) }
        )
        try _Concurrency.Task<Never, Never>.checkCancellation()
        return result
    }

    static func inspectQuestionnaireGraph(
        graph: ExchangeGraph,
        original: LosslessJSONValue,
        references: ExchangeGraph.ReferenceResolutionContext
    ) throws -> ProfileValidationResult {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let result = try evaluateGraph(
            graph: graph,
            original: original,
            requiredCodeSets: [:],
            references: references,
            recordBundleEvidence: nil,
            clinical: nil,
            questionnaire: true,
            inspect: { try $0.inspectedResult(at: $1) }
        )
        try _Concurrency.Task<Never, Never>.checkCancellation()
        return result
    }

    static func inspectStudyContextGraph(
        graph: ExchangeGraph,
        original: LosslessJSONValue,
        references: ExchangeGraph.ReferenceResolutionContext
    ) throws -> ProfileValidationResult {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let result = try evaluateGraph(
            graph: graph,
            original: original,
            requiredCodeSets: [:],
            references: references,
            recordBundleEvidence: nil,
            clinical: nil,
            studyContext: true,
            inspect: { try $0.inspectedResult(at: $1) }
        )
        try _Concurrency.Task<Never, Never>.checkCancellation()
        return result
    }

    static func inspectRecordingGraph(
        graph: ExchangeGraph,
        original: LosslessJSONValue,
        references: ExchangeGraph.ReferenceResolutionContext
    ) throws -> ProfileValidationResult {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let result = try evaluateGraph(
            graph: graph,
            original: original,
            requiredCodeSets: [:],
            references: references,
            recordBundleEvidence: nil,
            clinical: nil,
            recordingDocuments: true,
            inspect: { try $0.inspectedResult(at: $1) }
        )
        try _Concurrency.Task<Never, Never>.checkCancellation()
        return result
    }

    static func inspectLifecycleGraph(
        graph: ExchangeGraph, original: LosslessJSONValue, references: ExchangeGraph.ReferenceResolutionContext
    ) throws -> (ProfileValidationResult, BundleRuleEvidence?) {
        try _Concurrency.Task<Never, Never>.checkCancellation()
        let retractionRoot: RetractionProfileInspection.Checked?
        let inspect: (GraphTargetProfileProofs, Int) throws -> ProfileValidationResult?
        switch graph.kind {
        case .active:
            guard let root = original.object, !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
                return (unresolved("profile.unsupported-claim", "Bundle"), nil)
            }
            retractionRoot = nil
            inspect = { try $0.inspectActiveConversion(at: $1) }
        case .retraction:
            let root = try RetractionProfileInspection.inspect(original, type: "Bundle")
            guard root.catalog != nil else {
                try _Concurrency.Task<Never, Never>.checkCancellation()
                return (root.result, nil)
            }
            retractionRoot = root
            inspect = { try $0.inspectedResult(at: $1) }
        }
        var evidence: BundleRuleEvidence?
        let record: ((BundleRuleEvidence) -> Void)? = retractionRoot == nil ? nil : { evidence = $0 }
        let result = try evaluateGraph(
            graph: graph,
            original: original,
            requiredCodeSets: [:],
            references: references,
            recordBundleEvidence: record,
            clinical: nil,
            retractionRoot: retractionRoot,
            inspect: inspect
        )
        try _Concurrency.Task<Never, Never>.checkCancellation()
        return (result, evidence)
    }

    // swiftlint:disable:next function_parameter_count
    private static func evaluateGraph<Failure: Error>(
        graph: ExchangeGraph,
        original: LosslessJSONValue?,
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext?,
        recordBundleEvidence: ((BundleRuleEvidence) -> Void)?,
        clinical: ClinicalInspection?,
        questionnaire: Bool = false,
        studyContext: Bool = false,
        recordingDocuments: Bool = false,
        retractionRoot: RetractionProfileInspection.Checked? = nil,
        inspect: (GraphTargetProfileProofs, Int) throws(Failure) -> ProfileValidationResult?
    ) throws(Failure) -> ProfileValidationResult {
        guard case .object(let root) = original,
              case .array(let rawEntries)? = root["entry"], let entries = graph.bundle.entry,
              entries.count == rawEntries.count
        else {
            return unresolved("profile.graph-coverage", "Bundle")
        }
        var (errors, pending) = graphHeaderDiagnostics(root, retraction: retractionRoot)
        var recorder = recordBundleEvidence == nil ? nil : BundleRuleEvidence.Recorder(graph: graph, root: root, retraction: retractionRoot)
        let proofs = GraphTargetProfileProofs(
            graph: graph,
            rawEntries: rawEntries,
            requiredCodeSets: requiredCodeSets,
            references: references ?? ExchangeGraph.ReferenceResolutionContext(entries: entries),
            recordingTargets: recorder != nil,
            clinical: clinical,
            questionnaire: questionnaire,
            studyContext: studyContext,
            recordingDocuments: recordingDocuments,
            retractionProfiles: retractionRoot?.catalog != nil
        )
        let checkedEntryKeyContext = !StructuralRuleEvaluator.hasUnprovedModifierContext(root)
        for index in entries.indices {
            if checkedEntryKeyContext, let failure = BundleWrittenEntryChecks.entryKeyFailure(rawEntries[index], at: index) {
                errors.append(failure)
            }
            let result = try inspect(proofs, index)
            recorder?.observe(
                index: index,
                written: rawEntries[index],
                result: result,
                targets: proofs.provenanceTargets[index] ?? [],
                retraction: proofs.retractionEvidence[index]
            )
            guard let result else { continue }
            let findings = indexed(result, at: index)
            if result.outcome == .invalid { errors += findings } else if result.outcome == .indeterminate { pending += findings }
        }
        if let recorder {
            recordBundleEvidence?(recorder.finish())
        }
        return ProfileValidationResult(errors: errors, unresolved: pending)
    }

    private static func graphHeaderDiagnostics(
        _ root: [String: LosslessJSONValue],
        retraction: RetractionProfileInspection.Checked?
    ) -> (errors: [ProducerDiagnostic], pending: [ProducerDiagnostic]) {
        var errors: [ProducerDiagnostic] = []
        var pending = [
            diagnostic("profile.graph-coverage", "Bundle", "Full Bundle and supporting resource profiles require official validation")
        ]
        if let failure = collectionTotalDiagnostic(root) {
            errors.append(failure)
        }
        if let retraction {
            if retraction.result.outcome == .invalid {
                errors += retraction.result.diagnostics
            } else {
                pending += retraction.result.diagnostics
            }
        }
        return (errors, pending)
    }
}
