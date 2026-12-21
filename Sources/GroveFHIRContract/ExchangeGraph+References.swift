//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import ModelsR4


extension ExchangeGraph {
    enum LifecycleKind {
        case active
        case retraction
    }

    struct ReferenceResolutionContext {
        private struct ResolvedEntry {
            let index: Int
            let resource: ResourceProxy
        }

        private let resources: [String: ResolvedEntry]
        private let ambiguousURLs: Set<String>
        /// The fullUrls of the Device entries that claim the Grove Recording Device profile.
        let recordingDeviceURLs: Set<String>

        init(entries: [BundleEntry]) {
            var resources: [String: ResolvedEntry] = [:]
            var ambiguousURLs: Set<String> = []
            var recordingDeviceURLs: Set<String> = []
            for (index, entry) in entries.enumerated() {
                guard let fullURL = entry.fullUrl?.value?.url.absoluteString, let resource = entry.resource else { continue }
                if resources.updateValue(ResolvedEntry(index: index, resource: resource), forKey: fullURL) != nil {
                    ambiguousURLs.insert(fullURL)
                }
                if case .device(let device) = resource, device.meta?.profile?.contains(Profile.groveRecordingDevice) == true {
                    recordingDeviceURLs.insert(fullURL)
                }
            }
            self.resources = resources
            self.ambiguousURLs = ambiguousURLs
            self.recordingDeviceURLs = recordingDeviceURLs
        }

        func resource(for literal: String) -> ResourceProxy? {
            resources[literal]?.resource
        }

        // A profile proof refers to exactly one original Bundle entry.
        func entryIndex(for literal: String) -> Int? {
            guard !ambiguousURLs.contains(literal) else {
                return nil
            }
            return resources[literal]?.index
        }

        func resourceType(for literal: String) -> String? {
            resource(for: literal)?.resourceType
        }
    }

    static let transformSystem = "http://terminology.hl7.org/CodeSystem/iso-21089-lifecycle"
    static let participantSystem =
        "http://terminology.hl7.org/CodeSystem/provenance-participant-type"
    static let governedExtensionTargets: [String: Set<ResourceType>] = [
        "http://hl7.org/fhir/StructureDefinition/observation-gatewayDevice": [.device],
        "http://hl7.org/fhir/StructureDefinition/workflow-researchStudy": [.researchStudy]
    ]
    static let logicalPatientReservedSystems = Set([
        Canonicals.identifierRoleCodeSystem,
        Canonicals.lifecycleEventCodeSystem,
        Canonicals.retractionTargetRoleCodeSystem
    ].compactMap { $0.value?.url.absoluteString })
    private static let roleSystem = Canonicals.identifierRoleCodeSystemValue
    /// The reference policy's data-absent references at `Observation.hasMember`.
    private static let dataAbsentMemberPolicies = ExchangeContract.dataAbsentReferences.filter {
        $0.resourceType == ResourceType.observation.rawValue && $0.path == "hasMember"
    }

    @discardableResult
    static func validateGovernedReferenceTargets(
        entries: [BundleEntry],
        document: ValidationDocument
    ) throws(ExchangeGraphError) -> ReferenceResolutionContext {
        let context = ReferenceResolutionContext(entries: entries)
        for (index, entry) in entries.enumerated() {
            try validateGovernedReferences(in: entry.resource, context: context)
            try validateGovernedExtensions(in: entry.resource, entryIndex: index, document: document, context: context)
        }
        return context
    }

    private static func validateGovernedReferences(
        in resource: ResourceProxy?,
        context: ReferenceResolutionContext
    ) throws(ExchangeGraphError) {
        switch resource {
        case .observation(let observation):
            try validateObservationReferences(observation, context: context)
        case .questionnaireResponse(let response):
            try validateReference(
                response.subject,
                expected: [.patient],
                context: context,
                diagnosticBaseLocation: "QuestionnaireResponse.subject"
            )
        default:
            try validateRemainingGovernedReferences(in: resource, context: context)
        }
    }

    private static func validateRemainingGovernedReferences(
        in resource: ResourceProxy?,
        context: ReferenceResolutionContext
    ) throws(ExchangeGraphError) {
        switch resource {
        case .documentReference(let document):
            try validateReference(document.subject, expected: [.patient], context: context)
        case .visionPrescription(let prescription):
            try validateReference(prescription.patient, expected: [.patient], context: context)
        case .medicationAdministration(let administration):
            try validateReference(administration.subject, expected: [.patient], context: context)
            try validateReferences(administration.device ?? [], expected: [.device], context: context)
        case .medicationStatement(let statement):
            try validateReference(statement.subject, expected: [.patient], context: context)
        case .specimen(let specimen):
            try validateReference(specimen.subject, expected: [.patient], context: context)
            try validateReferences(specimen.parent ?? [], expected: [.specimen], context: context)
        case .device(let device):
            try validateReference(device.parent, expected: [.device], context: context)
            try validateReference(device.patient, expected: [.patient], context: context)
        case .researchSubject(let subject):
            try validateReference(subject.individual, expected: [.patient], context: context)
            try validateReference(subject.study, expected: [.researchStudy], context: context)
        case .researchStudy(let study):
            try validateReferences(study.`protocol` ?? [], expected: [.planDefinition], context: context)
        default:
            break
        }
    }

    private static func validateObservationReferences(
        _ observation: Observation,
        context: ReferenceResolutionContext
    ) throws(ExchangeGraphError) {
        try validateReference(observation.subject, expected: [.patient], context: context)
        try validateReference(observation.device, expected: [.device], context: context)
        // The guide binds `Observation.device` to the hardware that recorded the measurement: a Device entry it
        // resolves to claims the Grove Recording Device profile, never the application or host snapshot. An
        // identifier-only logical Device reference names external hardware and stays admitted.
        if let literal = observation.device?.reference?.value?.string, !context.recordingDeviceURLs.contains(literal) {
            throw .ruleViolation(.mobileExchangeReferenceTargetType)
        }
        // A member that carries only a data-absent reason names no target; the guide admits one only as the single
        // `hasMember` entry, where its reference policy lists the path and the Observation's profile. Beside other
        // members it is validated as an ordinary reference and refused for its shape.
        var members = observation.hasMember ?? []
        if members.count == 1, let member = members.first {
            let profiles = observation.meta?.profile ?? []
            if dataAbsentMemberPolicies.contains(where: { $0.admits(member, profiles: profiles) }) {
                members = []
            }
        }
        try validateReferences(members, expected: [.observation], context: context)
        try validateReferences(
            observation.derivedFrom ?? [],
            expected: [.documentReference, .observation, .questionnaireResponse],
            context: context
        )
        try validateReferences(observation.focus ?? [], expected: [.location], context: context)
        try validateReference(observation.specimen, expected: [.specimen], context: context)
    }

    static func validateReferences(
        _ references: [Reference],
        expected: Set<ResourceType>,
        context: ReferenceResolutionContext
    ) throws(ExchangeGraphError) {
        for reference in references {
            try validateReference(reference, expected: expected, context: context)
        }
    }

    static func validateReference(
        _ reference: Reference?,
        expected: Set<ResourceType>,
        context: ReferenceResolutionContext,
        diagnosticBaseLocation: String? = nil
    ) throws(ExchangeGraphError) {
        guard let reference else {
            return
        }
        let expectedTokens = Set(expected.map(\.rawValue))
        let literal = reference.reference?.value?.string
        let identifier = reference.identifier
        guard (literal != nil) != (identifier != nil) else {
            throw referenceViolation(.mobileExchangeReferenceShape, baseLocation: diagnosticBaseLocation)
        }
        if let literal {
            try validateLiteralReference(
                reference,
                literal: literal,
                expectedTokens: expectedTokens,
                context: context,
                diagnosticBaseLocation: diagnosticBaseLocation
            )
            return
        }
        guard reference.reference == nil, let identifier else {
            throw referenceViolation(.mobileExchangeReferenceShape, baseLocation: diagnosticBaseLocation)
        }
        try validateLogicalReference(
            reference,
            identifier: identifier,
            expected: expected,
            expectedTokens: expectedTokens,
            diagnosticBaseLocation: diagnosticBaseLocation
        )
    }

    private static func validateLiteralReference(
        _ reference: Reference,
        literal: String,
        expectedTokens: Set<String>,
        context: ReferenceResolutionContext,
        diagnosticBaseLocation: String?
    ) throws(ExchangeGraphError) {
        guard !literal.hasPrefix("#") else {
            throw referenceViolation(
                .mobileExchangeContainedResourceProhibited,
                baseLocation: diagnosticBaseLocation,
                field: "reference"
            )
        }
        guard let actualType = context.resourceType(for: literal) else {
            throw referenceViolation(
                .mobileExchangeResolvedReference,
                baseLocation: diagnosticBaseLocation,
                field: "reference"
            )
        }
        guard expectedTokens.contains(actualType) else {
            throw referenceViolation(
                .mobileExchangeReferenceTargetType,
                baseLocation: diagnosticBaseLocation,
                field: "reference"
            )
        }
        if let declaredType = reference.type?.value?.url.absoluteString,
           declaredType != actualType {
            throw referenceViolation(
                .mobileExchangeReferenceDeclaredType,
                baseLocation: diagnosticBaseLocation,
                field: "type"
            )
        }
    }

    private static func validateLogicalReference(
        _ reference: Reference,
        identifier: Identifier,
        expected: Set<ResourceType>,
        expectedTokens: Set<String>,
        diagnosticBaseLocation: String?
    ) throws(ExchangeGraphError) {
        let logicalPatient = expected == [.patient]
        guard let declaredType = reference.type?.value?.url.absoluteString,
              expectedTokens.contains(declaredType),
              let businessIdentifier = try? BusinessIdentifier(identifier) else {
            throw referenceViolation(
                logicalPatient ? .mobileExchangeLogicalPatientReference : .mobileExchangeReferenceShape,
                baseLocation: diagnosticBaseLocation
            )
        }
        let carriesGroveRole = identifier.type?.coding?.contains {
            $0.system?.value?.url.absoluteString == roleSystem
        } == true
        guard !logicalPatient || !carriesGroveRole else {
            throw referenceViolation(
                .mobileExchangeLogicalPatientReference,
                baseLocation: diagnosticBaseLocation,
                field: "identifier.type"
            )
        }
        guard !logicalPatient || !logicalPatientReservedSystems.contains(businessIdentifier.system.rawValue) else {
            throw referenceViolation(
                .mobileExchangeLogicalPatientReference,
                baseLocation: diagnosticBaseLocation,
                field: "identifier.system"
            )
        }
    }

    private static func referenceViolation(
        _ rule: ExchangeGraphRule,
        baseLocation: String?,
        field: String? = nil
    ) -> ExchangeGraphError {
        guard let baseLocation else {
            return .ruleViolation(rule)
        }
        return .contractViolation(ProducerDiagnostic(
            code: rule.rawValue,
            reason: rule.reason,
            location: field.map { "\(baseLocation).\($0)" } ?? baseLocation
        ))
    }

    static func validateGovernedExtensions(
        in resource: ResourceProxy?,
        entryIndex: Int,
        document: ValidationDocument,
        context: ReferenceResolutionContext
    ) throws(ExchangeGraphError) {
        guard resource != nil else {
            return
        }
        do {
            try validateGovernedExtensions(in: document.resourceObjects(at: entryIndex), context: context)
        } catch let error as ExchangeGraphError {
            throw error
        } catch {
            throw .ruleViolation(.mobileExchangeReferenceTargetType)
        }
    }

    static func validateGovernedExtensions(
        in objects: [[String: Any]],
        context: ReferenceResolutionContext
    ) throws(ExchangeGraphError) {
        for object in objects {
            guard let url = object["url"] as? String,
                  let expected = governedExtensionTargets[url] else {
                continue
            }
            guard let rawReference = object["valueReference"] as? [String: Any] else {
                throw .ruleViolation(.mobileExchangeReferenceShape)
            }
            let reference: Reference
            do {
                let data = try JSONSerialization.data(withJSONObject: rawReference)
                reference = try JSONDecoder().decode(Reference.self, from: data)
            } catch {
                throw .ruleViolation(.mobileExchangeReferenceTargetType)
            }
            try validateReference(reference, expected: expected, context: context)
        }
    }

    /// The kind of lifecycle assertion a Provenance's activity states, or `nil` when it states neither.
    ///
    /// Exactly one coding across the ISO transform and Grove retraction systems classifies it; more than one contradicts
    /// itself, and a coding outside the admitted one of its system names no assertion the guide defines.
    static func lifecycleKind(of provenance: Provenance) throws(ExchangeGraphError) -> LifecycleKind? {
        let codings = provenance.activity?.coding ?? []
        let iso = codings.filter { $0.system?.value?.url.absoluteString == transformSystem }
        let grove = codings.filter {
            $0.system?.value?.url.absoluteString
                == Canonicals.lifecycleEventCodeSystem.value?.url.absoluteString
        }
        guard !iso.isEmpty || !grove.isEmpty else {
            return nil
        }
        guard iso.count + grove.count == 1 else {
            throw .ruleViolation(.mobileExchangeLifecycleCoding)
        }
        if let coding = iso.first {
            guard coding.code?.value?.string == "transform" else {
                throw .ruleViolation(.mobileExchangeLifecycleCoding)
            }
            return .active
        }
        guard grove[0].code?.value?.string == RetractionRecord.lifecycleActivityCode else {
            throw .ruleViolation(.mobileExchangeLifecycleCoding)
        }
        return .retraction
    }

    static func hasRequiredTimes(_ provenance: Provenance) -> Bool {
        guard provenance.recorded.value != nil else {
            return false
        }
        switch provenance.occurred {
        case .dateTime(let dateTime):
            return dateTime.value != nil
        case .period(let period):
            return period.start?.value != nil || period.end?.value != nil
        case nil:
            return false
        }
    }

    static func exactAssembler(in provenance: Provenance) -> ProvenanceAgent? {
        let assemblers = provenance.agent.filter { agent in
            let participantCodings = agent.type?.coding?.filter {
                $0.system?.value?.url.absoluteString == participantSystem
            } ?? []
            return participantCodings.count == 1
                && participantCodings[0].code?.value?.string == "assembler"
        }
        guard assemblers.count == 1 else {
            return nil
        }
        return assemblers[0]
    }

    /// The fullUrls of the application Device entries a lifecycle Provenance may name as its assembler.
    static func applicationDeviceURLs(in entries: [BundleEntry]) -> Set<String> {
        Set(entries.compactMap { entry in
            guard case .device(let device)? = entry.resource,
                  device.meta?.profile?.contains(Profile.groveApplicationDevice) == true
                    || device.meta?.profile?.contains(HealthKitContract.applicationDeviceProfile) == true else {
                return nil
            }
            return entry.fullUrl?.value?.url.absoluteString
        })
    }

    /// A lifecycle Provenance names its assembler literally, as the shared application Device of the same Bundle.
    static func assemblerResolves(_ assembler: ProvenanceAgent, applicationURLs: Set<String>) -> Bool {
        guard assembler.who.identifier == nil, let reference = assembler.who.reference?.value?.string else {
            return false
        }
        return applicationURLs.contains(reference)
    }

    static func exactSourceEntity(
        in provenance: Provenance
    ) throws(ExchangeGraphError) -> RoledIdentifier {
        guard provenance.entity?.count == 1,
              let entity = provenance.entity?.first else {
            throw .ruleViolation(.mobileExchangeSingleSourceEntity)
        }
        guard entity.role.value == .source,
              entity.what.reference == nil,
              let identifier = entity.what.identifier,
              let sourceRecord = try? RoledIdentifier(identifier),
              sourceRecord.role == .sourceRecord,
              ExchangeIdentity.isCanonicalOpaqueIdentifierValue(sourceRecord.identifier.value) else {
            throw .ruleViolation(.mobileExchangeLogicalSourceEntity)
        }
        return sourceRecord
    }
}
