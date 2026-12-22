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
    private struct RecordedGraph {
        let json: Data
        let header: [String: LosslessJSONValue]
    }

    private let clinical: ClinicalInspection?
    private let questionnaire: Bool
    private let studyContext: Bool
    private let recordingDocuments: Bool
    private let retractionProfiles: Bool
    private(set) var retractionEvidence: [Int: RetractionProfileInspection.Checked] = [:]
    private var inspectedResults: [Int: ProfileValidationResult] = [:]
    private let kind: ExchangeGraph.Kind
    private let rawEntries: [LosslessJSONValue]
    private let entries: [BundleEntry]
    private let requiredCodeSets: [String: Set<Data>]
    private let references: ExchangeGraph.ReferenceResolutionContext
    private var results: [Int: ProfileValidationResult] = [:]
    private var heartRates: [Int: HeartRateRuleEvidence] = [:]
    private var deviceEvidence: [Int: DeviceProfileValidation.Evidence] = [:]
    private var evaluating: Set<Int> = []
    private let recordedGraph: RecordedGraph?
    private(set) var provenanceTargets: [Int: [BundleRuleEvidence.Target]] = [:]

    init(
        graph: ExchangeGraph,
        rawEntries: [LosslessJSONValue],
        requiredCodeSets: [String: Set<Data>],
        references: ExchangeGraph.ReferenceResolutionContext,
        recordingTargets: Bool = false,
        clinical: ClinicalInspection? = nil,
        questionnaire: Bool = false,
        studyContext: Bool = false,
        recordingDocuments: Bool = false,
        retractionProfiles: Bool = false
    ) {
        self.clinical = clinical
        self.questionnaire = questionnaire
        self.studyContext = studyContext
        self.recordingDocuments = recordingDocuments
        self.retractionProfiles = retractionProfiles
        self.kind = graph.kind
        self.rawEntries = rawEntries
        let entries = graph.bundle.entry ?? []
        self.entries = entries
        self.requiredCodeSets = requiredCodeSets
        // Keep only the original header after binding the shared entries by exact JSON token equality.
        if recordingTargets, var header = (try? LosslessJSONValue(parsing: graph.json))?.object,
           header.removeValue(forKey: "entry")?.array == rawEntries {
            self.references = .init(entries: entries)
            self.recordedGraph = .init(json: graph.json, header: header)
        } else {
            self.references = references
            self.recordedGraph = nil
        }
    }

    func recordsTargets(for graph: ExchangeGraph) -> Bool {
        kind == graph.kind && recordedGraph?.json == graph.json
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
            let capture = capturesHeartRate(written, at: index)
            result = WearableProfileValidator.validate(
                observation,
                written: written,
                requiredCodeSets: requiredCodeSets,
                references: references,
                targetProofs: self,
                evidenceBytes: capture ? written.canonicalBytes() : nil,
                recordHeartRateEvidence: capture ? { self.heartRates[index] = $0 } : nil
            )
        case .device:
            result = inspectDevice(written, at: index)
        case .provenance(let provenance) where kind == .active:
            result = ConversionProvenanceValidation.validate(
                provenance,
                written: written,
                references: references,
                targetProofs: self,
                recordTarget: targetRecorder(at: index)
            )
        case .planDefinition, .researchStudy, .researchSubject:
            guard kind == .active, let inspected = StudyProfileInspection.inspectUnprofiledContext(written) else {
                return nil
            }
            result = inspected
        default:
            return nil
        }
        results[index] = result
        return result
    }

    private func inspectDevice(_ written: LosslessJSONValue, at index: Int) -> ProfileValidationResult {
        let evidence = DeviceProfileValidation.evaluate(
            written,
            references: references,
            parentConforms: { literal, profile in
                self.establishes(literal: literal, written: literal, type: .device, profiles: [profile])
            }
        )
        deviceEvidence[index] = evidence
        return evidence.result
    }

    private func targetRecorder(at index: Int) -> ((BundleRuleEvidence.Target) -> Void)? {
        guard recordedGraph != nil else {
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
        if questionnaire, kind == .active, entries.indices.contains(index),
           case .questionnaireResponse = entries[index].resource {
            if let cached = inspectedResults[index] {
                return cached
            }
            guard let written = originalResource(at: index) else {
                return result(at: index)
            }
            let inspection = try QuestionnaireProfileInspection.inspect(written, expectedType: "QuestionnaireResponse")
            try _Concurrency.Task<Never, Never>.checkCancellation()
            inspectedResults[index] = inspection.result
            return inspection.result
        }
        if studyContext, kind == .active, entries.indices.contains(index), case .planDefinition = entries[index].resource {
            if let cached = inspectedResults[index] {
                return cached
            }
            guard let written = originalResource(at: index), let members = written.object,
                  !BundleWrittenEntryChecks.claims(in: members).isEmpty else {
                // A StudyContext snapshot is often an unprofiled protocol identity stub.
                return result(at: index)
            }
            let inspection = try StudyProfileInspection.inspect(written, expectedType: "PlanDefinition")
            try _Concurrency.Task<Never, Never>.checkCancellation()
            inspectedResults[index] = inspection.result
            return inspection.result
        }
        return try inspectDocumentEntry(at: index)
    }

    private func inspectDocumentEntry(at index: Int) throws -> ProfileValidationResult? {
        guard recordingDocuments || clinical != nil, kind == .active, entries.indices.contains(index),
              case .documentReference = entries[index].resource,
              let written = originalResource(at: index), let members = written.object else {
            return result(at: index)
        }
        if let cached = inspectedResults[index] {
            return cached
        }
        let claims = BundleWrittenEntryChecks.claims(in: members)
        guard BundleWrittenEntryChecks.matchesMode(claims, type: "DocumentReference") else {
            return result(at: index)
        }
        let inspected: ProfileValidationResult
        let recording = ExchangeGraph.canonicalStrings([Profile.groveSensorRecordingDocument])
        let document = ExchangeGraph.canonicalStrings([Profile.groveClinicalRecordDocument, Profile.groveClinicalRecordAttachment])
        if recordingDocuments, claims.contains(where: recording.contains) {
            inspected = try RecordingDocumentInspection.inspect(written)
        } else if let clinical, claims.contains(where: document.contains) {
            let link = attachmentLink(in: members, claims: claims)
            inspected = try clinical.inspect(written, claims: claims, link: link)
        } else {
            return result(at: index)
        }
        try _Concurrency.Task<Never, Never>.checkCancellation()
        inspectedResults[index] = inspected
        return inspected
    }

    /// The validated graph already enforces unique source records and prohibits cross-record literal references.
    private func attachmentLink(in members: [String: LosslessJSONValue], claims: [String]) -> ClinicalAttachmentLink {
        let attachment = ExchangeGraph.canonicalStrings([Profile.groveClinicalRecordAttachment])
        guard claims.contains(where: attachment.contains) else {
            return .notRequired
        }
        guard let relations = members["relatesTo"]?.array, relations.count == 1,
              let relation = relations.first?.object, let code = relation["code"]?.string,
              let reference = relation["target"]?.object else {
            return .unresolved
        }
        guard code == "appends", reference["identifier"] == nil else {
            return .malformedRelationship
        }
        guard let literal = reference["reference"]?.string, let index = references.entryIndex(for: literal), rawEntries.indices.contains(index),
              let rawURL = rawEntries[index].object?["fullUrl"]?.string, rawURL.utf8.elementsEqual(literal.utf8),
              let target = originalResource(at: index)?.object else {
            // No affirmative relationship proof is available. Clinical coverage stays unresolved.
            return .unresolved
        }
        guard target["resourceType"]?.string == "DocumentReference" else {
            return .wrongPrimary
        }
        let targetClaims = BundleWrittenEntryChecks.claims(in: target)
        guard BundleWrittenEntryChecks.matchesMode(targetClaims, type: "DocumentReference") else {
            return .unresolved
        }
        var required = [Profile.groveClinicalRecordDocument]
        if claims.contains(where: ExchangeGraph.canonicalStrings([Profile.healthkitClinicalRecordAttachment]).contains) {
            required.append(Profile.healthkitClinicalRecordDocument)
        }
        guard ExchangeGraph.canonicalStrings(required).allSatisfy(targetClaims.contains) else {
            return .wrongPrimary
        }
        return .matched
    }
}

extension GraphTargetProfileProofs {
    /// Use only the root assembler edge recorded for this original conversion.
    func hasSoleAssemblerDevice(at index: Int, entry: LosslessJSONValue, typed: Provenance) -> Bool {
        guard kind == .active, let root = originalResource(at: index)?.object, rawEntries[index] == entry,
              case .provenance(let original)? = entries[index].resource, original.agent.count == 1,
              let agents = root["agent"]?.array, agents.count == 1, typed.agent.count == 1,
              let who = agents[0].object?["who"]?.object, who.count == 1,
              let literal = typed.agent[0].who.reference?.value?.string, typed.agent[0].who.type == nil,
              original.agent[0].who.reference?.value?.string.utf8.elementsEqual(literal.utf8) == true,
              who["reference"]?.hasExactString(literal) == true,
              let device = references.entryIndex(for: literal), device != index,
              originalResource(at: device)?.object?["resourceType"]?.hasExactString("Device") == true,
              rawEntries[device].object?["fullUrl"]?.hasExactString(literal) == true,
              StructuralRuleEvaluator.modifierContextIsKnown(rawEntries[device]) else {
            return false
        }
        let edges = provenanceTargets[index]?.filter { $0.location.hasPrefix("Provenance.agent") }
        let expected = BundleRuleEvidence.Target(
            location: "Provenance.agent[0].who",
            expectedProfiles: GeneratedProvenanceValidation.assemblerClaims,
            entryIndex: device,
            status: .verified
        )
        return edges == [expected]
    }

    /// Follow only the checked root assembler and its own host. Source agents can claim the same profiles.
    func deviceStatuses(for provenances: [BundleRuleEvidence.ProvenanceEvidence]) -> [BundleRuleEvidence.Profile] {
        var indices = Set<Int>()
        for conversion in provenances where conversion.activeCoverage != nil {
            guard let profile = conversion.profile,
                  let plan = GeneratedProfileValidation.activeConversionRootAgentBindings[profile.identity],
                  plan.nonDeviceTargets.allSatisfy(profile.inapplicableReferences.contains),
                  let assembler = provenanceTargets[conversion.entryIndex]?.first(where: {
                      $0.location == "Provenance.agent[0].who" && $0.status == .verified
                  })?.entryIndex else {
                continue
            }
            indices.insert(assembler)
            if let literal = originalResource(at: assembler)?.object?["parent"]?.object?["reference"]?.string,
               let host = references.entryIndex(for: literal),
               let canonical = Profile.groveHostDevice.value?.url.absoluteString,
               deviceEvidence[host]?.establishes(profile: canonical) == true {
                indices.insert(host)
            }
        }
        return indices.sorted().flatMap { index -> [BundleRuleEvidence.Profile] in
            guard let resource = originalResource(at: index), let device = deviceEvidence[index],
                  device.identity.count == 3, device.establishes(profile: device.identity[1]),
                  StructuralRuleEvaluator.modifierContextIsKnown(rawEntries[index]) else {
                return []
            }
            return BundleWrittenEntryChecks.deviceStatuses(resource, at: index, canonical: device.identity[1])
        }
    }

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

extension GraphTargetProfileProofs {
    /// Called only after received active-graph validation has checked Study context links.
    func studyContextCardinalityEvidence(hasExactEnvelope: Bool) -> [StudyContextCardinalityEvidence] {
        guard kind == .active else {
            return []
        }
        return entries.indices.compactMap { index in
            switch entries[index].resource {
            case .planDefinition, .researchStudy, .researchSubject:
                return originalResource(at: index).flatMap {
                    StudyProfileInspection.contextCardinalityEvidence($0, at: index, checkedEntry: hasExactEnvelope ? rawEntries[index] : nil)
                }
            default:
                return nil
            }
        }
    }
}

extension GraphTargetProfileProofs {
    struct ObservationSource {
        let result: ProfileValidationResult
        let heartRate: HeartRateRuleEvidence?
        let copies: [BundleRuleEvidence.Profile]
    }

    private func capturesHeartRate(_ written: LosslessJSONValue, at index: Int) -> Bool {
        guard recordedGraph != nil, kind == .active, let root = written.object,
              let (profile, _) = ScalarObservationProfile.claim(in: root), profile.isHeartRate else {
            return false
        }
        return StructuralRuleEvaluator.modifierContextIsKnown(rawEntries[index])
    }

    /// The parent context and every sibling belong to the same original Bundle.
    func matchesObservationRoot(_ root: [String: LosslessJSONValue]) -> Bool {
        guard kind == .active, let recordedGraph, root.count == recordedGraph.header.count + 1 else {
            return false
        }
        return recordedGraph.header.allSatisfy { root[$0.key] == $0.value } && root["entry"]?.array == rawEntries
    }

    /// Read only results produced by the same graph traversal, including targets inspected out of order.
    func observationSource(at index: Int) -> ObservationSource? {
        guard recordedGraph != nil, kind == .active, let result = results[index],
              let root = originalResource(at: index)?.object, case .observation(let observation)? = entries[index].resource,
              let members = rawEntries[index].object, StructuralRuleEvaluator.modifierContextIsKnown(rawEntries[index]),
              root["_resourceType"] == nil, root["_meta"] == nil, root["meta"]?.object?.count == 1,
              let profiles = root["meta"]?.object?["profile"]?.array,
              let typed = observation.meta?.profile, profiles.count == typed.count,
              zip(profiles, typed).allSatisfy({ written, claim in
                  guard let literal = claim.value, literal.version == nil else {
                      return false
                  }
                  return written.hasExactString(literal.url.absoluteString)
              }) else {
            return nil
        }
        let copies = BundleWrittenEntryChecks.sourceOutputCopy(in: members, typed: observation, at: index)
        return .init(result: result, heartRate: heartRates[index], copies: copies)
    }
}
