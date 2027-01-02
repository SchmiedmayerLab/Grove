//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import GroveFHIRContract
public import GroveQuestionnaire
public import ModelsR4


/// An error occurring while exporting a natively declared questionnaire to FHIR.
public struct ExportError: LocalizedError {
    public let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }

    /// Runs `body`, whose error is described after `label` and the item `linkId` it concerns, such as "Item 'gate' cannot be
    /// written: ...".
    static func naming<Result>(_ linkId: String, as label: String = "Item", _ body: () throws -> Result) throws -> Result {
        do {
            return try body()
        } catch {
            let reason = (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
            throw ExportError("\(label) '\(linkId)' cannot be written: \(reason)")
        }
    }
}


/// What the export needs to know about the questionnaire beyond the item being written.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FHIRExportContext {
    /// Every task in the questionnaire, follow-ups included, keyed by its id; a condition names a task by its exact
    /// characters, as the form reads it.
    private let tasksById: [ExactText: GroveQuestionnaire.Questionnaire.Task]
    /// The first option with each id, by its exact characters, of every choice task, keyed by the task's id.
    private let optionsByTask: [ExactText: [ExactText: GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option]]
    let questionnaire: GroveQuestionnaire.Questionnaire

    init(_ questionnaire: GroveQuestionnaire.Questionnaire) {
        self.questionnaire = questionnaire
        tasksById = Dictionary(questionnaire.allTasks.map { (ExactText($0.id), $0) }) { first, _ in first }
        optionsByTask = tasksById.compactMapValues { task in
            guard case .choice(let config) = task.kind.variant else {
                return nil
            }
            return Dictionary(config.options.map { (ExactText($0.id), $0) }) { first, _ in first }
        }
    }

    /// The option with the id of the given choice question.
    func option(
        _ optionId: String,
        ofTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID
    ) -> GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option? {
        optionsByTask[ExactText(taskId)]?[ExactText(optionId)]
    }

    /// Whether FHIR records the answers of the given question as `dateTime`.
    func recordsDateTime(inTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID) -> Bool {
        guard case .dateTime(let config)? = tasksById[ExactText(taskId)]?.kind.variant else {
            return false
        }
        return config.style == .dateAndTime
    }

    /// A `Quantity` expressed in the unit the given question is answered in.
    ///
    /// qty-3 makes a coded `Quantity` without a system an error, so a unit whose system the
    /// question does not declare is carried as display text rather than as a code.
    func quantity(_ value: Double, unitCode: String?, forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID) throws -> Quantity {
        quantity(try value.shortestFHIRDecimal(of: "quantity", onTaskWithId: taskId), unitCode: unitCode, forTaskWithId: taskId)
    }

    private func quantity(
        _ value: FHIRPrimitive<FHIRDecimal>,
        unitCode: String?,
        forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID
    ) -> Quantity {
        let system = unitCode.flatMap { unitSystem(ofUnit: $0, forTaskWithId: taskId) }
        return Quantity(
            code: system == nil ? nil : unitCode?.asFHIRStringPrimitive(),
            system: system?.asFHIRURIPrimitive(),
            unit: unitCode?.asFHIRStringPrimitive(),
            value: value
        )
    }

    /// The `Quantity` of a condition on the given question, with the unit identity the question records it in.
    func conditionQuantity(
        _ value: Decimal,
        system: URL?,
        code: String?,
        unit: String?,
        forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID
    ) -> Quantity {
        let recorded = if case .numeric(let config)? = tasksById[ExactText(taskId)]?.kind.variant {
            config.recordedUnit(ofConditionWith: system, code: code, text: unit)
        } else {
            RecordedQuantityUnit(system: system, code: code, text: unit)
        }
        return Quantity(recorded, value: FHIRPrimitive(FHIRDecimal(value)))
    }

    private func unitSystem(ofUnit code: String, forTaskWithId taskId: GroveQuestionnaire.Questionnaire.Task.ID) -> URL? {
        guard case .numeric(let config)? = tasksById[ExactText(taskId)]?.kind.variant else {
            return nil
        }
        return config.unitOptions.first { $0.code.utf8.elementsEqual(code.utf8) }?.system ?? config.unitSystem
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire {
    /// Authoring-time diagnostics for a FHIR questionnaire: everything that would keep
    /// this renderer from administering it faithfully, as human-readable findings.
    ///
    /// Run this in study tooling and tests so unsupported features surface at build
    /// time instead of in front of participants. An empty result means the
    /// questionnaire converts cleanly and carries no administration warnings.
    public static func authoringDiagnostics(
        for questionnaire: ModelsR4.Questionnaire,
        clock: QuestionnaireClock,
        using options: ConversionOptions = .init()
    ) -> [String] {
        do {
            let converted = try GroveQuestionnaire.Questionnaire(questionnaire, clock: clock, using: options)
            return converted.metadata.administrationWarnings
        } catch {
            return [error.localizedDescription]
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.Questionnaire {
    /// Exports a natively declared Grove questionnaire as a FHIR R4 `Questionnaire`.
    ///
    /// The export is lossless for text: it writes the base `Questionnaire.Metadata.language`,
    /// every base string, and one `translation` extension per language on each of them.
    ///
    /// Together with `ModelsR4.QuestionnaireResponse.init(_:)` this closes the round
    /// trip: instruments authored with the Swift DSL serve FHIR-native consumers.
    public init(
        _ questionnaire: GroveQuestionnaire.Questionnaire,
        repositoryID: RepositoryID? = nil
    ) throws {
        guard let url = questionnaire.metadata.url else {
            throw ContractError.missingQuestionnaireURL
        }
        guard ContractRules.isValidQuestionnaireURL(url.absoluteString) else {
            throw ContractError.invalidQuestionnaireCanonical(url.absoluteString)
        }
        guard let version = questionnaire.metadata.version else {
            throw ContractError.missingQuestionnaireVersion
        }
        guard ContractRules.isSemanticVersion(version) else {
            throw ContractError.invalidQuestionnaireVersion(version)
        }
        guard !version.contains("|"), !version.contains("#") else {
            throw ContractError.invalidQuestionnaireCanonical("\(url.absoluteString)|\(version)")
        }
        guard questionnaire.metadata.language != nil else {
            throw ContractError.missingQuestionnaireLanguage
        }
        if let language = questionnaire.conflictingTranslationLanguage {
            throw ContractError.conflictingTranslation(language)
        }
        try self.init(projecting: questionnaire)
        self.id = repositoryID?.primitive
        self.meta = Meta(profile: [Profile.groveQuestionnaire])
    }

    /// The questionnaire as its expressions read it, which needs no canonical: it is never exported, so it claims no
    /// profile.
    init(projecting questionnaire: GroveQuestionnaire.Questionnaire) throws {
        self.init(status: FHIRPrimitive(Self.publicationStatus(of: questionnaire.metadata.lifecycle)))
        // Grove questionnaires are administered to the app participant. Declaring Patient keeps
        // every native export inside the Grove Questionnaire profile and lets pair validation reject
        // a response whose subject targets a different resource type.
        self.subjectType = [FHIRPrimitive(ResourceType.patient)]
        applyMetadata(questionnaire.metadata)
        let items = try Self.items(of: questionnaire)
        guard !items.isEmpty else {
            throw ContractError.emptyQuestionnaire
        }
        self.item = items
        // Custom kinds write extensions as they choose; the questionnaire stays one that FHIRModels reads and encodes.
        if FHIRElementNesting.hasCustomKinds(questionnaire), let tooDeep = FHIRElementNesting.firstTooDeep(in: self) {
            throw ExportError(FHIRElementNesting.refusal(tooDeep, outsideItems: "the questionnaire outside its items"))
        }
    }

    private static func publicationStatus(
        of lifecycle: GroveQuestionnaire.Questionnaire.PublicationLifecycle
    ) -> PublicationStatus {
        switch lifecycle {
        case .draft: .draft
        case .active: .active
        case .retired: .retired
        case .unknown: .unknown
        }
    }

    /// The top-level items, each authored section wrapped in the group it was read from.
    private static func items(of questionnaire: GroveQuestionnaire.Questionnaire) throws -> [QuestionnaireItem] {
        let context = FHIRExportContext(questionnaire)
        var items: [QuestionnaireItem] = []
        for section in questionnaire.sections {
            let sectionItems = try QuestionnaireItem.items(for: section, using: context)
            guard !sectionItems.isEmpty else {
                continue
            }
            guard let groupId = section.fhirGroupId else {
                // A section synthesized around ungrouped top-level items is not a FHIR group;
                // re-emitting it would publish a linkId nobody authored.
                items.append(contentsOf: sectionItems)
                continue
            }
            var group = QuestionnaireItem(
                linkId: groupId.asFHIRStringPrimitive(),
                type: FHIRPrimitive(QuestionnaireItemType.group)
            )
            if !section.title.base.isEmpty {
                group.text = section.title.asFHIRStringPrimitive()
            }
            if !section.codes.isEmpty {
                group.code = section.codes.map(\.fhirCoding)
            }
            var extensions = (section.shortTitle.map { [.shortText($0)] } ?? []) + (section.observationExtraction?.fhirExtensions ?? [])
            if section.isHidden {
                extensions.append(.hidden)
            }
            try group.applyCondition(section.enabledCondition, using: context, extensions: &extensions)
            group.extension = extensions.isEmpty ? nil : extensions
            group.item = sectionItems
            items.append(group)
        }
        return items
    }

    private mutating func applyMetadata(_ metadata: GroveQuestionnaire.Questionnaire.Metadata) {
        var resourceExtensions = [
            Extension(
                url: Canonicals.versionAlgorithm,
                value: .coding(Coding(
                    code: "semver".asFHIRStringPrimitive(),
                    system: Canonicals.versionAlgorithmCodeSystem
                ))
            )
        ]
        resourceExtensions.append(contentsOf: metadata.variables.map { variable in
            Extension(
                url: "http://hl7.org/fhir/StructureDefinition/variable",
                value: .expression(Expression(
                    expression: variable.expression.asFHIRStringPrimitive(),
                    language: FHIRPrimitive(ModelsR4.FHIRString("text/fhirpath")),
                    name: variable.name.asFHIRStringPrimitive()
                ))
            )
        })
        if metadata.entryMode != .random {
            resourceExtensions.append(Extension(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-entryMode",
                value: .code(FHIRPrimitive(ModelsR4.FHIRString(metadata.entryMode.rawValue)))
            ))
        }
        self.extension = resourceExtensions
        if let url = metadata.url {
            self.url = url.asFHIRURIPrimitive()
        }
        self.version = metadata.version?.asFHIRStringPrimitive()
        self.language = metadata.language.map { FHIRPrimitive(ModelsR4.FHIRString($0)) }
        self.title = metadata.title.base.isEmpty ? nil : metadata.title.asFHIRStringPrimitive()
        self.name = metadata.title.base.isEmpty ? nil : metadata.title.base
            .components(separatedBy: .alphanumerics.inverted).joined().asFHIRStringPrimitive()
        self.description_fhir = metadata.explainer.base.isEmpty ? nil : metadata.explainer.asFHIRStringPrimitive()
        self.purpose = metadata.purpose?.asFHIRStringPrimitive()
        self.useContext = metadata.useContexts.isEmpty ? nil : metadata.useContexts.map(\.fhirUsageContext)
        self.publisher = metadata.publisher?.asFHIRStringPrimitive()
        self.copyright = metadata.copyright?.asFHIRStringPrimitive()
    }
}


extension ModelsR4.Extension {
    /// Marks an item, and with it everything beneath it, as hidden from the user.
    static var hidden: Extension {
        Extension(
            url: "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden",
            value: .boolean(FHIRPrimitive(FHIRBool(true)))
        )
    }

    /// The abbreviated title constrained displays fall back to (SDC `shortText`).
    @available(iOS 18, macOS 15, watchOS 11, *)
    static func shortText(_ shortTitle: GroveQuestionnaire.Questionnaire.LocalizedText) -> Extension {
        Extension(
            url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-shortText",
            value: .string(shortTitle.asFHIRStringPrimitive())
        )
    }
}
