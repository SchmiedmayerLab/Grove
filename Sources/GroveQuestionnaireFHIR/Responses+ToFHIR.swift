//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

private import FHIRModelsExtensions
public import Foundation
public import GroveFHIRContract
public import GroveQuestionnaire
public import ModelsR4


/// An error that occurred when converting a Grove `QuestionnaireResponses` object into a FHIR R4 `QuestionnaireResponse`
struct FHIRResponseConversionError: LocalizedError {
    let errorDescription: String?
    
    init(_ message: String) {
        errorDescription = message
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.QuestionnaireResponses {
    /// A custom response value that can be expressed as one or more FHIR R4 `QuestionnaireResponseItemAnswer`
    public protocol CustomResponseValueProtocolWithFHIRSupport: CustomResponseValueProtocol { // swiftlint:disable:this type_name
        /// Generates a FHIR R4 [`QuestionnaireResponseItemAnswer`](https://build.fhir.org/questionnaireresponse-definitions.html#QuestionnaireResponse.item.answer) for this custom value.
        ///
        /// - throws: If the response was invalid, or there was some other error turning it into a `ModelsR4.QuestionnaireResponseItemAnswer`.
        /// - returns: An array of `ModelsR4.QuestionnaireResponseItemAnswer` objects, which will be inserted into the `ModelsR4.QuestionnaireResponse` to which this response belongs.
        ///     In most cases this array should contain only a single element, but if the custom response represents multiple actual responses, it should contain one element per response.
        ///
        /// Elements in an answer may enclose each other at most eight deep, not counting response items and answers, and the
        /// items beneath an answer nest no deeper than ``GroveQuestionnaire/Questionnaire/maximumItemNesting`` levels in the
        /// response; the export refuses a response with deeper ones, in any status.
        func toFHIR(
            for task: GroveQuestionnaire.Questionnaire.Task
        ) throws -> [ModelsR4.QuestionnaireResponseItemAnswer]
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireResponse {
    private static var electronicCompletionMode: Extension {
        Extension(
            url: "http://hl7.org/fhir/StructureDefinition/questionnaireresponse-completionMode",
            value: .codeableConcept(CodeableConcept(coding: [
                Coding(
                    code: "ELECTRONIC".asFHIRStringPrimitive(),
                    display: "electronic data".asFHIRStringPrimitive(),
                    system: "http://terminology.hl7.org/CodeSystem/v3-ParticipationMode".asFHIRURIPrimitive()
                )
            ]))
        )
    }

    /// Creates a FHIR R4 `QuestionnaireResponse` from a Grove `QuestionnaireResponses`.
    ///
    /// The generated response mirrors the questionnaire's structure: answers within FHIR
    /// groups are wrapped in items carrying the group linkIds, and answers to questions
    /// nested beneath another question are nested beneath the parent's answer.
    ///
    /// - parameter other: The collected Grove responses to convert.
    /// - parameter subject: Who the answers are about (`QuestionnaireResponse.subject`),
    ///     typically a reference to the study participant.
    /// - parameter author: Who recorded the answers (`QuestionnaireResponse.author`).
    /// - parameter source: Who supplied the answers (`QuestionnaireResponse.source`).
    /// - parameter status: The response's lifecycle state; pass `.inProgress` when
    ///     exporting a partially answered draft.
    /// - parameter identifier: A business identifier for the response. By default,
    ///     Grove uses the questionnaire canonical as its system and the response UUID as its value.
    /// - parameter repositoryID: A repository-assigned logical id for the resource. Leave it `nil`
    ///     unless the caller already holds an id assignment from the receiving repository.
    /// - parameter locale: The locale the questionnaire was rendered in. The language it selects
    ///     (`Questionnaire.renderingLanguage(for:)`) becomes `QuestionnaireResponse.language`, and items carry
    ///     their question text only when that is the questionnaire's base language.
    /// - parameter authored: The caller-persisted instant at which the response was authored.
    /// - parameter authoredTimeZone: The explicit zone used to serialize `authored`.
    public init(
        _ other: GroveQuestionnaire.QuestionnaireResponses,
        subject: Reference? = nil,
        author: Reference? = nil,
        source: Reference? = nil,
        status: QuestionnaireResponseStatus = .completed,
        identifier: Identifier? = nil,
        repositoryID: RepositoryID? = nil,
        renderedIn locale: Locale,
        authored: Date,
        authoredTimeZone: TimeZone
    ) throws {
        try self.init(
            other,
            subject: subject,
            author: author,
            source: source,
            status: status,
            identifier: identifier,
            repositoryID: repositoryID,
            renderedIn: locale,
            authored: authored,
            authoredTimeZone: authoredTimeZone,
            writerContext: nil
        )
    }

    /// The response with `writerContext` applied, as ``ResourceBuilder`` exports it. A completed or amended response is checked
    /// once it is complete, so that its expressions read every element it states, against `exportedQuestionnaire`, the
    /// questionnaire written beside it, or else the questionnaire written without a repository id.
    init( // swiftlint:disable:this function_default_parameter_at_end
        _ other: GroveQuestionnaire.QuestionnaireResponses,
        subject: Reference? = nil,
        author: Reference? = nil,
        source: Reference? = nil,
        status: QuestionnaireResponseStatus,
        identifier: Identifier?,
        repositoryID: RepositoryID?,
        renderedIn locale: Locale,
        authored: Date,
        authoredTimeZone: TimeZone,
        writerContext: QuestionnaireWriterContext?,
        exportedQuestionnaire: ModelsR4.Questionnaire? = nil
    ) throws {
        // The response states these as given; the completion check encodes them.
        guard !FHIRElementNesting.isTooDeep([subject, author, source, identifier] as [Any?]) else {
            throw FHIRResponseConversionError(
                "The subject, author, source or identifier nests elements deeper than \(FHIRElementNesting.maximumDepth) levels"
            )
        }
        guard let baseLanguage = other.questionnaire.metadata.language,
              let language = other.questionnaire.renderingLanguage(for: locale) else {
            throw ContractError.missingQuestionnaireLanguage
        }
        // The calculated answers are settled once, for the items and for the check. A view of follow-up answers is written
        // as the whole response it belongs to, which the check reads.
        let answers = other.root
        let answersRevision = answers.revision
        let settled = answers.settled(status: status, authored: authored, in: authoredTimeZone)
        // A custom kind's encoder, or its questionnaire item, may change the answers while they are written; the check then
        // reads other answers. The settled answers may be a copy, so both are checked.
        let revision = settled.revision
        try self.init(
            settled,
            subject: subject,
            author: author,
            source: source,
            status: status,
            identifier: identifier,
            repositoryID: repositoryID,
            authored: authored,
            authoredTimeZone: authoredTimeZone,
            inBaseLanguage: language.caseInsensitiveCompare(baseLanguage) == .orderedSame,
            droppingUnconvertibleAnswers: false
        )
        self.language = FHIRPrimitive(ModelsR4.FHIRString(language))
        if let writerContext {
            apply(writerContext: writerContext)
        }
        if [.completed, .amended].contains(status) {
            func refuseChangedAnswers() throws {
                guard settled.revision == revision, answers.revision == answersRevision else {
                    throw FHIRResponseConversionError(
                        "The answers changed while the response was built, so the response cannot be \(status.rawValue)."
                    )
                }
            }
            try refuseChangedAnswers()
            try refuseUndecidedEnablement(of: settled, in: exportedQuestionnaire, status: status)
            try refuseChangedAnswers()
        }
    }

    /// A best-effort, non-exportable snapshot of the answers so far, for expression evaluation.
    ///
    /// An answer that cannot be expressed in FHIR yet — a half-entered number in an
    /// integer item, say — is left out rather than failing the conversion, which would
    /// take every expression in the form down with it. This internal snapshot deliberately omits
    /// `authored`; expression evaluation must not read the wall clock or masquerade as an export.
    init(evaluating responses: GroveQuestionnaire.QuestionnaireResponses) throws {
        try self.init(
            responses,
            status: .inProgress,
            identifier: nil,
            repositoryID: nil,
            authored: nil,
            authoredTimeZone: nil,
            inBaseLanguage: true,
            droppingUnconvertibleAnswers: true
        )
    }

    /// The response for `other`, whose calculated answers are already settled for `status`.
    private init(
        _ other: GroveQuestionnaire.QuestionnaireResponses,
        subject: Reference? = nil,
        author: Reference? = nil,
        source: Reference? = nil,
        status: QuestionnaireResponseStatus,
        identifier: Identifier?,
        repositoryID: RepositoryID?,
        authored: Date?,
        authoredTimeZone: TimeZone?,
        inBaseLanguage: Bool,
        droppingUnconvertibleAnswers: Bool
    ) throws {
        self.init(status: .init(status))
        if !droppingUnconvertibleAnswers {
            self.meta = Meta(profile: [Profile.groveQuestionnaireResponse])
            self.id = repositoryID?.primitive
        }
        if let authored {
            guard let authoredTimeZone else {
                throw FHIRResponseConversionError("authoredTimeZone is required with authored")
            }
            // The offset at `authored` itself: a named zone would put the repeated DST hour one hour early.
            self.authored = try FHIRPrimitive(DateTime(date: authored, timeZone: authoredTimeZone.fixedOffset(at: authored)).withASCIISeconds())
        }
        self.subject = subject
        self.author = author
        self.source = source
        if !droppingUnconvertibleAnswers {
            self.extension = [Self.electronicCompletionMode]
            guard let url = other.questionnaire.metadata.url else {
                throw ContractError.missingQuestionnaireURL
            }
            guard let version = other.questionnaire.metadata.version else {
                throw ContractError.missingQuestionnaireVersion
            }
            guard ContractRules.isSemanticVersion(version) else {
                throw ContractError.invalidQuestionnaireVersion(version)
            }
            let canonical = "\(url.absoluteString)|\(version)"
            guard !url.absoluteString.contains("|"),
                  !url.absoluteString.contains("#"),
                  !version.contains("|"),
                  !version.contains("#") else {
                throw ContractError.invalidQuestionnaireCanonical(canonical)
            }
            self.questionnaire = FHIRPrimitive(Canonical(stringLiteral: canonical))
            let responseIdentifier = identifier ?? Identifier(
                system: url.asFHIRURIPrimitive(),
                value: other.id.uuidString.lowercased().asFHIRStringPrimitive()
            )
            do {
                _ = try BusinessIdentifier(responseIdentifier)
            } catch {
                throw ContractError.incompleteResponseIdentifier
            }
            self.identifier = responseIdentifier
        }
        let items = try Self.items(
            for: other,
            inBaseLanguage: inBaseLanguage,
            droppingUnconvertibleAnswers: droppingUnconvertibleAnswers
        )
        // An empty `item` array is invalid FHIR JSON; omit the element instead.
        self.item = items.isEmpty ? nil : items
    }

    /// Whether `items` nest deeper than `levels` levels, the first level being 1, counting items beneath items and beneath
    /// answers. The walk is depth first and stops at the first item beyond the limit.
    private static func nest(_ items: [QuestionnaireResponseItem], deeperThan levels: Int) -> Bool {
        var pending = items.map { ($0, 1) }
        while let (item, level) = pending.popLast() {
            guard level <= levels else {
                return true
            }
            pending += (item.item ?? []).map { ($0, level + 1) }
            pending += (item.answer ?? []).flatMap { $0.item ?? [] }.map { ($0, level + 1) }
        }
        return false
    }

    /// The response items for the questionnaire's sections, in section order.
    private static func items(
        for other: GroveQuestionnaire.QuestionnaireResponses,
        inBaseLanguage: Bool,
        droppingUnconvertibleAnswers: Bool
    ) throws -> [QuestionnaireResponseItem] {
        var items: [QuestionnaireResponseItem] = []
        for section in other.questionnaire.sections {
            let sectionItems = try other.responses.toFHIR(
                section: section,
                of: other.questionnaire,
                inBaseLanguage: inBaseLanguage,
                droppingUnconvertibleAnswers: droppingUnconvertibleAnswers
            )
            guard !sectionItems.isEmpty else {
                continue
            }
            // An answer writer may nest items beneath its answers; the response nests no deeper than a questionnaire.
            let groupLevels = section.fhirGroupId == nil ? 0 : 1
            guard !Self.nest(sectionItems, deeperThan: GroveQuestionnaire.Questionnaire.maximumItemNesting - groupLevels) else {
                throw FHIRResponseConversionError(
                    "The answers of section '\(section.id)' nest items deeper than "
                        + "\(GroveQuestionnaire.Questionnaire.maximumItemNesting) levels"
                )
            }
            if let groupId = section.fhirGroupId {
                // The section mirrors a FHIR group: wrap its answers in the group's item.
                var wrapper = QuestionnaireResponseItem(linkId: groupId.asFHIRStringPrimitive())
                if inBaseLanguage && !section.title.base.isEmpty {
                    wrapper.text = section.title.base.asFHIRStringPrimitive()
                }
                wrapper.item = sectionItems
                items.append(wrapper)
            } else {
                items.append(contentsOf: sectionItems)
            }
        }
        return items
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses.Responses {
    struct FHIRConversionContext {
        /// All tasks in the questionnaire, in the current context.
        ///
        /// For non-nested tasks, this simply contains all root-level tasks in the questionnaire.
        /// For nested tasks, this contains all nested tasks for the nested task's parent task.
        let allTasks: [GroveQuestionnaire.Questionnaire.Task]
        let questionnaire: GroveQuestionnaire.Questionnaire
        let inBaseLanguage: Bool
    }

    /// Builds the flat response items for a set of tasks (used for choice-option
    /// follow-up responses, which FHIR nests beneath the selected answer).
    func toFHIR(using context: FHIRConversionContext) throws -> [QuestionnaireResponseItem] {
        let items = try self.compactMap { taskId, response in
            guard let task = context.allTasks.first(where: { $0.id == taskId }) else {
                throw FHIRResponseConversionError("Unable to find task '\(taskId)'")
            }
            return try response.toFHIR(using: .init(task: task, questionnaire: context.questionnaire, inBaseLanguage: context.inBaseLanguage))
        }
        // sort the items by task
        let tasksIdsByOverallPosition: [String: Int] = context.allTasks
            .enumerated()
            .reduce(into: [:]) { $0[$1.element.id] = $1.offset }
        let positioned = try items.map { item -> (item: QuestionnaireResponseItem, position: Int) in
            let linkId = try item.getLinkId()
            guard let position = tasksIdsByOverallPosition[linkId] else {
                throw FHIRResponseConversionError(
                    "Response item '\(linkId)' is not present in the validated task scope \(context.allTasks.map(\.id))"
                )
            }
            return (item, position)
        }
        return positioned.sorted { $0.position < $1.position }.map(\.item)
    }

    /// Builds the response items for one section, restoring the questionnaire's structure (see
    /// ``Questionnaire/Section/itemTree(makeItem:makeGroup:)``).
    fileprivate func toFHIR(
        section: GroveQuestionnaire.Questionnaire.Section,
        of questionnaire: GroveQuestionnaire.Questionnaire,
        inBaseLanguage: Bool,
        droppingUnconvertibleAnswers: Bool
    ) throws -> [QuestionnaireResponseItem] {
        try section.itemTree { task, nested in
            var item: QuestionnaireResponseItem?
            do {
                // The subscript yields an empty response for unanswered tasks; toFHIR maps those to nil.
                item = try self[task.id].toFHIR(using: .init(task: task, questionnaire: questionnaire, inBaseLanguage: inBaseLanguage))
            } catch {
                guard droppingUnconvertibleAnswers else {
                    throw error
                }
            }
            guard !nested.isEmpty else {
                return item
            }
            // The items beneath a question are enabled only while it has an answer, which then carries them. Answers kept for a
            // child of an unanswered question go on the item itself, where the pair rules report them.
            var parent = item ?? QuestionnaireResponseItem(linkId: task.id.asFHIRStringPrimitive())
            if var answers = parent.answer, !answers.isEmpty {
                answers[0].item = (answers[0].item ?? []) + nested
                parent.answer = answers
            } else {
                parent.item = (parent.item ?? []) + nested
            }
            return parent
        } makeGroup: { group, items in
            var wrapper = QuestionnaireResponseItem(linkId: group.id.asFHIRStringPrimitive())
            if inBaseLanguage && !group.title.base.isEmpty {
                // A QuestionnaireResponse group item carries the group's text, never its enableWhen.
                wrapper.text = group.title.base.asFHIRStringPrimitive()
            }
            wrapper.item = items
            return wrapper
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option {
    /// The option's coding, carrying its base display when `displayed`: a response rendered in a translation
    /// identifies the answer by system and code alone.
    func toFHIRCoding(displayed: Bool) -> Coding {
        let display: FHIRPrimitive<ModelsR4.FHIRString>? = displayed ? title.base.asFHIRStringPrimitive() : nil
        var coding = if let fhirCoding {
            Coding(code: fhirCoding.code.asFHIRStringPrimitive(), display: display, system: fhirCoding.system?.asFHIRURIPrimitive())
        } else {
            Coding(code: id.asFHIRStringPrimitive(), display: display, system: nil)
        }
        if let weight {
            // Carry the definitional weight onto the answer so consumers can score
            // responses without resolving the questionnaire.
            coding.extension = [
                Extension(
                url: "http://hl7.org/fhir/StructureDefinition/itemWeight",
                value: .decimal(FHIRPrimitive(FHIRDecimal(weight)))
            )
            ]
        }
        return coding
    }

    /// The FHIR answer value for a selected option, typed to match the
    /// `answerOption` the option was created from.
    func toFHIRAnswerValue(displayed: Bool) throws -> QuestionnaireResponseItemAnswer.ValueX {
        switch answerValue {
        case .string(let string):
            return .string(string.asFHIRStringPrimitive())
        case .integer(let integer):
            guard let value = Int32(exactly: integer) else {
                throw FHIRResponseConversionError("Integer answer option out of range")
            }
            return .integer(FHIRPrimitive(FHIRInteger(value)))
        case .date(let components):
            guard let date = components.optionFHIRDate else {
                throw FHIRResponseConversionError("Date answer option is missing a year or is not a date of the calendar")
            }
            return .date(FHIRPrimitive(date))
        case .time(let components):
            return .time(FHIRPrimitive(FHIRTime(timeOf: components)))
        case nil:
            return .coding(toFHIRCoding(displayed: displayed))
        }
    }
}


extension QuestionnaireResponseItem {
    fileprivate func getLinkId() throws -> String {
        if let linkId = linkId.value?.string {
            return linkId
        } else {
            throw FHIRResponseConversionError("Unable to get linkId")
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponseItemAnswer {
    init(_ attachment: QuestionnaireResponses.CollectedAttachment) throws {
        // Mapped loading keeps large attachments from being copied wholesale into memory
        // before encoding.
        let data = try Data(contentsOf: attachment.url, options: .mappedIfSafe)
        self.init(value: .attachment(.init(
            // att-1: inline data requires a contentType; fall back to the generic binary
            // type when the platform did not record one for the file.
            contentType: (attachment.contentType ?? .octetStream).rawValue.asFHIRStringPrimitive(),
//                        creation: <#T##FHIRPrimitive<DateTime>?#>, // not easy bc eg an imported photo/file will likely not be brand new...
            data: FHIRPrimitive(Base64Binary(data.base64EncodedString())),
            hash: FHIRPrimitive(Base64Binary(data.attachmentSHA1.base64EncodedString())),
            id: attachment.id.uuidString.asFHIRStringPrimitive(),
            size: data.count.asFHIRUnsignedIntegerPrimitive(),
            title: attachment.filename.asFHIRStringPrimitive(),
        )))
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.QuestionnaireResponses {
    /// The answers as a completed or amended response states them: every calculated item recomputed at `authored`, in
    /// its zone, so evaluating the response again later on any device yields the same values.
    fileprivate func settled(
        status: QuestionnaireResponseStatus,
        authored: Date?,
        in timeZone: TimeZone?
    ) -> GroveQuestionnaire.QuestionnaireResponses {
        guard [.completed, .amended].contains(status), let authored, let timeZone,
              let engine = questionnaire.expressionEngine as? FHIRQuestionnaireExpressionEngine else {
            return self
        }
        var questionnaire = questionnaire
        questionnaire.expressionEngine = engine.reading(.fixed(at: authored, in: timeZone))
        let settled = GroveQuestionnaire.QuestionnaireResponses(id: id, questionnaire: questionnaire)
        settled.responses = responses
        return settled
    }
}
