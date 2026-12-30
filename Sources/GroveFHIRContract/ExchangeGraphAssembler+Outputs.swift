//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import ModelsR4

// MARK: - Outputs

extension ExchangeGraphAssembler {
    fileprivate static let manualEntry = Extension(
        url: Canonicals.recordingMethod,
        value: .coding(Coding(code: "manual-entry", display: "Manual entry", system: Canonicals.recordingMethodCodeSystem))
    )

    /// Envelope identifiers, then any the converter already stated that they do not repeat.
    private static func identifiers(_ assigned: [Identifier], keeping converter: [Identifier]) -> [Identifier] {
        assigned + converter.filter { existing in
            !assigned.contains { $0.system == existing.system && $0.value == existing.value }
        }
    }

    /// Every output with its identities and links applied; a derived child names the primary it derives from, and an
    /// appended document the primary document it appends to.
    fileprivate func decoratedOutputs(of draft: ExchangeRecordDraft, surroundings: Surroundings) throws -> [DecoratedOutput] {
        var outputs = try draft.outputs.map { try decorate($0, draft: draft, surroundings: surroundings) }
        let primaryURL = outputs[0].url
        for (index, output) in draft.outputs.enumerated() where index > 0 {
            let primary = Reference(reference: primaryURL.asFHIRStringPrimitive())
            switch outputs[index].resource {
            case .observation(var observation) where output.derivedFromPrimary:
                observation.derivedFrom = [primary]
                outputs[index].resource = .observation(observation)
            case .document(var document) where output.appendsToPrimary:
                document.relatesTo = [DocumentReferenceRelatesTo(code: FHIRPrimitive(.appends), target: primary)]
                outputs[index].resource = .document(document)
            default:
                break
            }
        }
        let members = zip(draft.outputs, outputs).filter { $0.0.memberOfPrimary }.map(\.1.url)
        if !members.isEmpty, case .observation(var observation) = outputs[0].resource {
            observation.hasMember = (observation.hasMember ?? []) + members.map {
                Reference(reference: $0.asFHIRStringPrimitive(), type: "Observation".asFHIRURIPrimitive())
            }
            outputs[0].resource = .observation(observation)
        }
        return outputs
    }

    private func decorate(
        _ output: ExchangeOutputDraft,
        draft: ExchangeRecordDraft,
        surroundings: Surroundings
    ) throws -> DecoratedOutput {
        let identity = try draft.sourceRecord.output(role: output.role, discriminator: output.discriminator)
        let artifact = try output.artifactFormatCode.map {
            try draft.sourceRecord.artifact(formatCode: $0, partIndex: output.artifactPartIndex)
        }
        let writerRecord = try output.writerRecord.map(writerRecordIdentity)
        var identifiers = [draft.sourceRecord.identifier.fhirIdentifier, identity.fhirIdentifier]
        if let artifact {
            identifiers.append(artifact.fhirIdentifier)
        }
        identifiers += output.clearIdentifiers
        if let writerRecord {
            identifiers.append(writerRecord.identity.fhirIdentifier)
        }
        // The version travels beside the writer-record identity on every output that states one.
        let writerVersion = writerRecord.map { writerRecord in
            Extension(url: Canonicals.writerRecordVersion, value: .string(writerRecord.version.asFHIRStringPrimitive()))
        }
        let resource = try decoratedResource(
            output,
            draft: draft,
            identifiers: identifiers,
            writerVersion: writerVersion,
            surroundings: surroundings
        )
        return DecoratedOutput(identity: identity, url: try identity.fullURLString, artifact: artifact, resource: resource)
    }

    private func applyWriterAndTrailing(
        _ writerVersion: Extension?,
        _ trailing: [Extension],
        // swiftlint:disable:next discouraged_optional_collection
        onto extensions: inout [Extension]?
    ) {
        if let writerVersion {
            extensions.append(writerVersion)
        }
        trailing.forEach { extensions.append($0) }
    }

    private func decorate(
        _ observation: inout Observation,
        links: ExchangeOutputDraft.Links,
        wasUserEntered: Bool,
        surroundings: Surroundings
    ) {
        if links.contains(.subject) {
            observation.subject = surroundings.subject
        }
        if links.contains(.recordingDevice), let deviceURL = surroundings.observationDeviceURL {
            observation.device = Reference(reference: deviceURL.asFHIRStringPrimitive())
        }
        if links.contains(.manualEntry), wasUserEntered {
            observation.extension.replace(Self.manualEntry)
        }
        if links.contains(.gateway), let gatewayURL = surroundings.gatewayURL {
            observation.extension.replace(
                Extension(url: Canonicals.gatewayDevice, value: .reference(Reference(reference: gatewayURL.asFHIRStringPrimitive())))
            )
        }
        if links.contains(.studies) {
            for study in surroundings.studyReferences {
                observation.extension.append(Extension(url: Canonicals.researchStudy, value: .reference(study)))
            }
        }
    }

    private func decorate(_ document: inout DocumentReference, links: ExchangeOutputDraft.Links, surroundings: Surroundings) {
        if links.contains(.subject) {
            document.subject = surroundings.subject
        }
        if links.contains(.recordingDevice) {
            document.author = [surroundings.recordingURL, surroundings.converterURL].compactMap { url in
                url.map { Reference(reference: $0.asFHIRStringPrimitive()) }
            }
        }
        if links.contains(.studies), !surroundings.studyReferences.isEmpty {
            // The studies follow whatever context the adapter stated, such as a period or its own related outputs.
            var context = document.context ?? DocumentReferenceContext()
            context.related = (context.related ?? []) + surroundings.studyReferences
            document.context = context
        }
    }

    private func decorate(
        subject: inout Reference,
        // swiftlint:disable:next discouraged_optional_collection
        extensions: inout [Extension]?,
        links: ExchangeOutputDraft.Links,
        surroundings: Surroundings
    ) {
        if links.contains(.subject) {
            subject = surroundings.subject
        }
        if links.contains(.studies) {
            for study in surroundings.studyReferences {
                extensions.append(Extension(url: Canonicals.researchStudy, value: .reference(study)))
            }
        }
    }

    private func writerRecordIdentity(_ record: ExchangeOutputDraft.WriterRecord) throws -> (identity: RoledIdentifier, version: String) {
        let identity = try envelope.identityScope.writerRecord(
            subject: envelope.subject.identifier,
            writerApplication: BusinessIdentifier(
                system: IdentifierSystem(Canonicals.appleBundleIdentifierSystem),
                value: record.writerApplication
            ),
            writerRecordID: record.syncIdentifier
        )
        return (identity, record.version)
    }

    /// The output resource with its identifiers and envelope links applied.
    private func decoratedResource(
        _ output: ExchangeOutputDraft,
        draft: ExchangeRecordDraft,
        identifiers: [Identifier],
        writerVersion: Extension?,
        surroundings: Surroundings
    ) throws -> ExchangeOutputDraft.Resource {
        switch output.resource {
        case .observation(var observation):
            observation.identifier = identifiers
            decorate(&observation, links: output.links, wasUserEntered: output.wasUserEntered, surroundings: surroundings)
            if let writerVersion {
                observation.extension.append(writerVersion)
            }
            output.trailingExtensions.forEach { observation.extension.append($0) }
            return .observation(observation)
        case .document(var document):
            document.identifier = identifiers
            document.date = FHIRPrimitive(try ExchangeInstant.fhirInstant(draft.instant))
            decorate(&document, links: output.links, surroundings: surroundings)
            if let writerVersion {
                document.extension.append(writerVersion)
            }
            output.trailingExtensions.forEach { document.extension.append($0) }
            return .document(document)
        case .medicationStatement(var statement):
            statement.identifier = Self.identifiers(identifiers, keeping: statement.identifier ?? [])
            decorate(subject: &statement.subject, extensions: &statement.extension, links: output.links, surroundings: surroundings)
            applyWriterAndTrailing(writerVersion, output.trailingExtensions, onto: &statement.extension)
            return .medicationStatement(statement)
        case .medicationAdministration(var administration):
            administration.identifier = identifiers
            decorate(
                subject: &administration.subject,
                extensions: &administration.extension,
                links: output.links,
                surroundings: surroundings
            )
            applyWriterAndTrailing(writerVersion, output.trailingExtensions, onto: &administration.extension)
            return .medicationAdministration(administration)
        case .visionPrescription(var prescription):
            prescription.identifier = identifiers
            decorate(subject: &prescription.patient, extensions: &prescription.extension, links: output.links, surroundings: surroundings)
            applyWriterAndTrailing(writerVersion, output.trailingExtensions, onto: &prescription.extension)
            return .visionPrescription(prescription)
        }
    }
}

// Expose the output decoration the assembler `assemble` calls: it cannot be `private` in another file.
extension ExchangeGraphAssembler {
    func assembledOutputs(of draft: ExchangeRecordDraft, surroundings: Surroundings) throws -> [DecoratedOutput] {
        try decoratedOutputs(of: draft, surroundings: surroundings)
    }
}
