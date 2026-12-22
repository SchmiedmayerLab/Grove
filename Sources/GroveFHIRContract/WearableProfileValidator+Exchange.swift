//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
import Foundation
import ModelsR4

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
    static func evaluateGraph<Failure: Error>(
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
}
