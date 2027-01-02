//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

// swiftlint:disable file_types_order file_length

private import Algorithms
private import FHIRModelsExtensions
private import FHIRPathParser
public import Foundation
private import GroveFoundation
public import GroveQuestionnaire
public import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
private typealias ConversionError = GroveQuestionnaire.Questionnaire.ConversionError
@available(iOS 18, macOS 15, watchOS 11, *)
private typealias Option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire {
    /// Controls conversion behaviour when creating a Grove `Questionnaire` from a FHIR R4 `Questionnaire`
    public struct ConversionOptions: Sendable {
        /// All known question kinds, with the builtin ones at the end of the list.
        fileprivate let knownQuestionKinds: [any QuestionKindDefinition.Type]
        /// Whether conversion refuses questionnaires that must not be administered:
        /// `retired` ones, and ones outside their `effectivePeriod`. Disable only for
        /// tooling that inspects rather than administers.
        fileprivate let enforcesPublicationLifecycle: Bool
        /// App-supplied resources for SDC `launchContext` (e.g. the study participant's
        /// `Patient`), keyed by the context name expressions reference (`%patient`).
        fileprivate let launchContext: [String: ResourceProxy]
        /// Resolves external `answerValueSet` canonicals to ValueSets the app ships
        /// (ideally pre-expanded); `nil` values fail the conversion loudly.
        fileprivate let resolveValueSet: (@Sendable (URL) -> ModelsR4.ValueSet?)?

        public init(
            extraQuestionKinds: [any QuestionKindDefinition.Type] = [],
            enforcesPublicationLifecycle: Bool = true,
            launchContext: [String: ResourceProxy] = [:],
            resolveValueSet: (@Sendable (URL) -> ModelsR4.ValueSet?)? = nil
        ) {
            self.knownQuestionKinds = extraQuestionKinds + GroveQuestionnaire.Questionnaire.builtinQuestionKinds
            self.enforcesPublicationLifecycle = enforcesPublicationLifecycle
            self.launchContext = launchContext
            self.resolveValueSet = resolveValueSet
        }
    }
    
    /// An error that occured when creating a Grove `Questionnaire` from a FHIR R4 `Questionnaire`
    public enum ConversionError: LocalizedError {
        /// The input FHIR questionnaire didn't contain any questions.
        case emptyQuestionnaire
        /// The input FHIR questionnaire contained a nonstandard question kind for which there was no matching `QuestionKindDefinition`.
        case unhandledNonstandardQuestionKind(taskLinkId: String)
        /// A `minQuantity` or `maxQuantity` of the item has a `comparator`, so it states a bound no answer can satisfy.
        case quantityBoundWithComparator(taskLinkId: String)
        /// An `enableWhen` condition of the item can never be evaluated, because of its operator, the answer it states, or an
        /// item without answers that it asks about.
        case unevaluableCondition(taskLinkId: String, question: String, problem: QuestionnaireEnablement.Condition.Problem)
        /// The item has several `enableWhen` conditions and no `enableBehavior`, so how they combine is open.
        case missingEnableBehavior(taskLinkId: String)
        /// The item lies deeper than ``GroveQuestionnaire/Questionnaire/maximumItemNesting``.
        case itemNestedTooDeeply(taskLinkId: String)
        /// Some unspecified problem was encountered.
        case other(String)
        
        public var errorDescription: String? {
            switch self {
            case .emptyQuestionnaire:
                "Empty Questionnaire"
            case .unhandledNonstandardQuestionKind(let taskLinkId):
                """
                Unable to parse questionnaire item for task '\(taskLinkId)'.
                No matching task definition.
                """
            case .quantityBoundWithComparator(let taskLinkId):
                "A quantity bound of item '\(taskLinkId)' has a comparator, which no answer can satisfy."
            case let .unevaluableCondition(taskLinkId, question, problem):
                "The condition on item '\(taskLinkId)' about question '\(question)' cannot be evaluated: \(Self.reason(for: problem))."
            case .missingEnableBehavior(let taskLinkId):
                "Item '\(taskLinkId)' has several enableWhen conditions, but no enableBehavior says how they combine."
            case .itemNestedTooDeeply(let taskLinkId):
                "Item '\(taskLinkId)' lies deeper than \(GroveQuestionnaire.Questionnaire.maximumItemNesting) levels of items."
            case .other(let message):
                message
            }
        }

        private static func reason(for problem: QuestionnaireEnablement.Condition.Problem) -> String {
            switch problem {
            case .answerUnitWithoutSystem: "its unit has a code but no system"
            case .answerWithComparator: "its quantity has a comparator"
            case .answerUnordered: "its operator needs an order that its answer type does not have"
            case .answerIncomplete: "its answer has no code or value to compare"
            case .answerUnreadable: "its answer is not a valid value"
            case .questionNotAnswerable: "the item it asks about has no answers"
            default: "its answer has a type that does not fit the question"
            }
        }
    }
    
    /// Creates a Grove `Questionnaire` from a FHIR R4 `Questionnaire`.
    ///
    /// - parameter other: A FHIR R4 Questionnaire
    /// - parameter clock: What the time functions read: `QuestionnaireClock.live(in:)` while a participant answers,
    ///   ``QuestionnaireClock/authored(_:)`` to evaluate a stored response. The conversion reads it once, for
    ///   publication-lifecycle warnings, relative date bounds and initial values.
    /// - parameter options: Additional options to control the conversion process. Use this to specify e.g. custom question kinds.
    public init(
        _ other: ModelsR4.Questionnaire,
        clock: QuestionnaireClock,
        using options: ConversionOptions = .init()
    ) throws(ConversionError) {
        // The conversion calls itself for each level, so this comes before everything else.
        try Self.refuseDeepNesting(in: other)
        let conversionClock = FHIRPathClock(instant: clock.instant(), timeZone: clock.timeZone)
        let rules = try Self.enableWhenRules(of: other)
        try Self.refuseUnevaluableConditions(in: rules)
        let metadata = try Self.metadata(of: other, at: conversionClock.instant, using: options, rules: rules)
        // R4: a resource with unprocessed modifier extensions must not be processed as if
        // their meaning were understood; none are supported, so conversion refuses them.
        if let modifier = other.modifierExtension?.first {
            throw .other("Unsupported modifierExtension '\(modifier.url.value?.url.absoluteString ?? "?")' on the questionnaire.")
        }
        let (usesExpressions, variables) = try Self.expressionUsage(of: other)
        var engine: FHIRQuestionnaireExpressionEngine?
        if usesExpressions || !variables.isEmpty || !options.launchContext.isEmpty {
            do {
                engine = try FHIRQuestionnaireExpressionEngine(
                    questionnaire: other,
                    variables: variables,
                    launchContext: try options.launchContext.mapValues { try FHIRPathNode.encoding($0) },
                    clock: clock
                )
            } catch {
                throw .other("Failed to set up the expression engine: \(error)")
            }
        }
        let sections = try other.toSections(using: options, engine: engine, clock: conversionClock)
        do {
            self = try .validated(metadata: metadata, sections: sections)
        } catch {
            throw .other("\(error)")
        }
        self.expressionEngine = engine
    }

    private static func metadata(
        of other: ModelsR4.Questionnaire,
        at instant: Date,
        using options: ConversionOptions,
        rules: PairEnableWhenRules
    ) throws(ConversionError) -> Metadata {
        guard let id = other.url?.value?.url.absoluteString ?? other.id?.value?.string else {
            throw .other("Missing both 'url' and 'id' fields. At least one must be present.")
        }
        let lifecycle: PublicationLifecycle = switch other.status.value {
        case .draft: .draft
        case .active, nil: .active
        case .retired: .retired
        case .unknown: .unknown
        }
        if options.enforcesPublicationLifecycle && lifecycle == .retired {
            // Administering a retired instrument is a study-conduct error.
            throw .other("Questionnaire '\(id)' is retired and must not be administered.")
        }
        return Metadata(
            id: id,
            url: other.url?.value?.url,
            version: other.version?.value?.string,
            language: other.language?.value?.string,
            title: .init(other.title) ?? "",
            explainer: .init(other.description_fhir) ?? "",
            purpose: .init(other.purpose),
            lifecycle: lifecycle,
            publisher: other.publisher?.value?.string,
            copyright: other.copyright?.value?.string,
            administrationWarnings: try administrationWarnings(of: other, lifecycle: lifecycle, at: instant, rules: rules),
            entryMode: entryMode(of: other),
            variables: try other.sdcVariables(),
            useContexts: try (other.useContext ?? []).map { context throws(ConversionError) in try .init(context) }
        )
    }

    /// Conditions that don't prevent administering the questionnaire, but that the app should surface.
    private static func administrationWarnings(
        of other: ModelsR4.Questionnaire,
        lifecycle: PublicationLifecycle,
        at instant: Date,
        rules: PairEnableWhenRules
    ) throws(ConversionError) -> [String] {
        var warnings: [String] = []
        if lifecycle == .draft {
            warnings.append("The questionnaire is a draft.")
        }
        // FHIRModels has already parsed valid dateTime lexemes. Converting the parsed values
        // must still fail explicitly: silently ignoring one boundary can administer an
        // instrument outside its authorized period.
        if let startValue = other.effectivePeriod?.start?.value {
            do {
                let start = try startValue.asNSDate() as Date
                if instant < start {
                    warnings.append("The questionnaire is not yet effective (effectivePeriod starts \(start)).")
                }
            } catch {
                throw .other("Questionnaire effectivePeriod.start cannot be evaluated: \(error)")
            }
        }
        if let endValue = other.effectivePeriod?.end?.value {
            do {
                let end = try endValue.asNSDate() as Date
                if instant > end {
                    warnings.append("The questionnaire is past its effectivePeriod (ended \(end)).")
                }
            } catch {
                throw .other("Questionnaire effectivePeriod.end cannot be evaluated: \(error)")
            }
        }
        // rendering-styleSensitive: the spec says a renderer that ignores styling
        // should not render such questionnaires; surface it instead of silence.
        if case .boolean(let styleSensitive)? = other.extensions(
            for: "http://hl7.org/fhir/StructureDefinition/rendering-styleSensitive"
        ).first?.value, styleSensitive.value?.bool == true {
            warnings.append("The questionnaire declares itself style-sensitive; this renderer does not apply rendering-style/xhtml.")
        }
        warnings += identityWarnings(in: other.item ?? [])
        warnings += conditionWarnings(in: rules)
        return warnings
    }

    private static func refuseDeepNesting(in other: ModelsR4.Questionnaire) throws(ConversionError) {
        var level = other.item ?? []
        for _ in 0..<maximumItemNesting {
            level = level.flatMap { $0.item ?? [] }
        }
        if let item = level.first {
            throw .itemNestedTooDeeply(taskLinkId: item.linkId.value?.string ?? "?")
        }
    }

    private static func enableWhenRules(of other: ModelsR4.Questionnaire) throws(ConversionError) -> PairEnableWhenRules {
        do {
            return PairEnableWhenRules(definitions: try (other.item ?? []).map { try PairRules.object($0) })
        } catch {
            throw .other("The enableWhen conditions cannot be read: \(error)")
        }
    }

    /// Refuses a condition that no answer can decide because of its operator, the answer it states, or the item it asks about,
    /// and several conditions without an `enableBehavior`. The pair rules reject a completed response when nothing else
    /// decides whether the item is enabled.
    private static func refuseUnevaluableConditions(in rules: PairEnableWhenRules) throws(ConversionError) {
        let refused: Set<QuestionnaireEnablement.Condition.Problem> = [
            .answerTypeMismatch, .answerUnordered, .answerIncomplete, .answerUnreadable, .answerUnitWithoutSystem, .answerWithComparator,
            .questionNotAnswerable
        ]
        for item in rules.items {
            if item.problems.contains(.behaviorMissing) {
                throw .missingEnableBehavior(taskLinkId: item.linkID ?? "?")
            }
            for condition in item.conditions {
                if let problem = condition.problems.first(where: refused.contains) {
                    throw .unevaluableCondition(taskLinkId: item.linkID ?? "?", question: condition.linkID ?? "?", problem: problem)
                }
            }
        }
    }

    /// Reports every other enableWhen condition without an outcome, such as one about an unknown item: an item that depends on
    /// it alone stays hidden, whatever the participant answers.
    private static func conditionWarnings(in rules: PairEnableWhenRules) -> [String] {
        rules.items.filter(\.hasValidConditions).flatMap { item in
            let elements = item.definition["enableWhen"] as? [FHIRJSONObject] ?? []
            return zip(elements, item.conditions).filter { !$1.problems.isEmpty }.map { element, _ in
                "The enableWhen condition on item '\(item.linkID ?? "?")' has no outcome for any answer "
                    + "to question '\(element["question"] as? String ?? "?")', so it never applies."
            }
        }
    }

    /// A coding without a system matches only an answer coding without a system, so every enableWhen
    /// `answerCoding` and every `answerOption` coding without one is reported. A quantity without a unit code has no
    /// order, so an ordered comparison with one, which never applies, is reported too.
    private static func identityWarnings(in items: [ModelsR4.QuestionnaireItem]) -> [String] {
        items.flatMap { item in
            let linkId = item.linkId.value?.string ?? "?"
            var warnings: [String] = []
            for condition in item.enableWhen ?? [] {
                if case .coding(let coding) = condition.answer, coding.system?.value == nil {
                    let code = coding.code?.value?.string ?? "?"
                    warnings.append("The enableWhen coding '\(code)' on item '\(linkId)' has no system, so it matches only answers without a system.")
                }
                let ordered: [QuestionnaireItemOperator] = [.greaterThan, .lessThan, .greaterThanOrEqual, .lessThanOrEqual]
                if case .quantity(let quantity) = condition.answer, quantity.code?.value == nil,
                   let comparison = condition.operator.value, ordered.contains(comparison) {
                    warnings.append("The enableWhen quantity on item '\(linkId)' has no unit code, so '\(comparison.rawValue)' never applies.")
                }
            }
            for option in item.answerOption ?? [] {
                if case .coding(let coding) = option.value, coding.system?.value == nil {
                    let code = coding.code?.value?.string ?? "?"
                    warnings.append("The answer option '\(code)' on item '\(linkId)' has no system, so only enableWhen codings without a system match it.")
                }
            }
            return warnings + identityWarnings(in: item.item ?? [])
        }
    }

    private static func entryMode(of other: ModelsR4.Questionnaire) -> EntryMode {
        guard case .code(let code)? = other.extensions(
            for: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-entryMode"
        ).first?.value, let mode = (code.value?.string).flatMap({ EntryMode(rawValue: $0) }) else {
            return .random
        }
        return mode
    }

    /// Walks the FHIR item tree, rejecting content that must not be administered, and reports
    /// whether the questionnaire uses expressions and which `variable`s it declares.
    ///
    /// Duplicate linkIds are invalid FHIR (que-2) but author-suppliable; walking the tree covers
    /// group linkIds too, and surfaces a conversion error rather than tripping the native model's
    /// programmer-error check.
    static func expressionUsage(
        of other: ModelsR4.Questionnaire
    ) throws(ConversionError) -> (usesExpressions: Bool, variables: [FHIRQuestionnaireExpressionEngine.Variable]) {
        var seenIds: Set<String> = []
        var usesExpressions = false
        var variables: [FHIRQuestionnaireExpressionEngine.Variable] = []
        // A `variable` is visible to the declaring element and its descendants, so an
        // item-level declaration carries the linkIds it covers.
        func collectVariables(
            of element: some FHIRTypeWithExtensions,
            scope: FHIRQuestionnaireExpressionEngine.Variable.Scope
        ) throws(ConversionError) {
            for variable in try element.sdcVariables() {
                variables.append(.init(name: variable.name, expression: variable.expression, scope: scope))
            }
        }
        func check(_ items: [ModelsR4.QuestionnaireItem]) throws(ConversionError) {
            for item in items {
                if let modifier = item.modifierExtension?.first {
                    let url = modifier.url.value?.url.absoluteString ?? "?"
                    throw .other("Unsupported modifierExtension '\(url)' on item '\(item.linkId.value?.string ?? "?")'.")
                }
                if let linkId = item.linkId.value?.string, !seenIds.insert(linkId).inserted {
                    throw .other("Duplicate linkId '\(linkId)' in questionnaire.")
                }
                try collectVariables(of: item, scope: .item(item.linkId.value?.string ?? "", covering: item.linkIdsIncludingDescendants()))
                if SDCExpressionURLs.all.contains(where: { !item.extensions(for: $0).isEmpty }) {
                    usesExpressions = true
                }
                try check(item.item ?? [])
            }
        }
        try collectVariables(of: other, scope: .global)
        try check(other.item ?? [])
        return (usesExpressions, variables)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
private struct ConversionContext {
    let options: GroveQuestionnaire.Questionnaire.ConversionOptions
    /// The clock the conversion read once, for relative date bounds and initial values.
    let clock: FHIRPathClock
    /// The FHIR questionnaire being converted
    let questionnaire: ModelsR4.Questionnaire
    /// The expression engine, when the questionnaire uses SDC expression features.
    var engine: FHIRQuestionnaireExpressionEngine?
    /// The (non-top-level) FHIR groups enclosing the current items, outermost first.
    var groupPath: [GroveQuestionnaire.Questionnaire.Task.Group] = []
    /// The linkId of the question item the current items are nested under, if any.
    var parentTaskId: String?
    /// The linkIds of every item of the questionnaire, compared as the questionnaire's check compares identifiers.
    var linkIds: Set<String> = []
}


/// The SDC/core extension URLs that require the expression engine.
private enum SDCExpressionURLs {
    static let enableWhen = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
    static let calculated = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-calculatedExpression"
    static let initial = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-initialExpression"
    static let targetConstraint = "http://hl7.org/fhir/StructureDefinition/targetConstraint"

    static let all: [FHIRPrimitive<FHIRURI>] = [
        FHIRPrimitive(FHIRURI(stringLiteral: enableWhen)),
        FHIRPrimitive(FHIRURI(stringLiteral: calculated)),
        FHIRPrimitive(FHIRURI(stringLiteral: initial)),
        FHIRPrimitive(FHIRURI(stringLiteral: targetConstraint))
    ]
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.Questionnaire {
    fileprivate func toSections(
        using options: GroveQuestionnaire.Questionnaire.ConversionOptions,
        engine: FHIRQuestionnaireExpressionEngine? = nil,
        clock: FHIRPathClock
    ) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> [GroveQuestionnaire.Questionnaire.Section] {
        guard let items = item, !items.isEmpty else {
            throw .emptyQuestionnaire
        }
        var linkIds: Set<String> = []
        var pending = items
        while let next = pending.popLast() {
            linkIds.insert(next.linkId.value?.string ?? "")
            pending += next.item ?? []
        }
        return try topLevelGroups(of: items, taken: linkIds).map { item, isSynthesized throws(GroveQuestionnaire.Questionnaire.ConversionError) in
            let linkId = try item.getLinkId()
            guard item.type.value == .group else {
                throw .other("Top-level item '\(linkId)' is not a group")
            }
            let context = ConversionContext(
                options: options,
                clock: clock,
                questionnaire: self,
                engine: engine,
                linkIds: linkIds
            )
            return try item.toSection(using: context, isSynthesized: isSynthesized)
        }
    }

    /// The top-level items, with each run of non-`group` items wrapped into a synthesized group,
    /// so that every section is backed by a group item.
    /// `taken` holds the linkIds of every item of the questionnaire.
    private func topLevelGroups(
        of items: [ModelsR4.QuestionnaireItem],
        taken: Set<String>
    ) throws(ConversionError) -> [(item: ModelsR4.QuestionnaireItem, isSynthesized: Bool)] {
        var topLevelItems: [(item: ModelsR4.QuestionnaireItem, isSynthesized: Bool)] = []
        var itemsIterator = items.makeIterator()
        // A synthesized group takes an id that no item of the questionnaire has.
        var nextGroupIdx = 0
        while let item = itemsIterator.next() {
            guard let itemType = item.type.value else {
                throw .other("QuestionnaireItem is missing 'type'")
            }
            if itemType == .group {
                topLevelItems.append((item, false))
                continue
            }
            while taken.contains("___\(nextGroupIdx)") {
                nextGroupIdx += 1
            }
            var groupedItems = [item]
            var nextGroup: ModelsR4.QuestionnaireItem?
            while let nextItem = itemsIterator.next() {
                // gobble up all following non-group items, until we reach the next group
                guard let nextItemType = nextItem.type.value else {
                    throw .other("QuestionnaireItem is missing 'type'")
                }
                guard nextItemType != .group else {
                    nextGroup = nextItem
                    break
                }
                groupedItems.append(nextItem)
            }
            let group = ModelsR4.QuestionnaireItem(
                item: groupedItems,
                linkId: "___\(nextGroupIdx)".asFHIRStringPrimitive(),
                type: .init(.group)
            )
            topLevelItems.append((group, true))
            nextGroupIdx += 1
            if let nextGroup {
                topLevelItems.append((nextGroup, false))
            }
        }
        return topLevelItems
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireItem {
    /// - invariant: the item must be a top-level `group` item.
    fileprivate func toSection(
        using context: ConversionContext,
        isSynthesized: Bool
    ) throws(ConversionError) -> GroveQuestionnaire.Questionnaire.Section {
        guard type.value == .group else {
            throw .other("Not a group item!")
        }
        let linkId = try getLinkId()
        guard let nestedItems = item, !nestedItems.isEmpty else {
            // do we want to allow this? be a little more lenient here?
            throw .other("Empty top-level group!")
        }
        return .init(
            id: linkId,
            title: isSynthesized ? "" : .init(self.text) ?? "",
            shortTitle: isSynthesized ? nil : shortText(),
            // A group gates its items with enableWhen or an SDC enableWhenExpression, like any item.
            enabledCondition: try ownCondition(using: context),
            tasks: try nestedItems.flatMap2 { item throws(ConversionError) in
                try item.toTasks(using: context)
            },
            codes: itemCodes(),
            observationExtraction: try .init(self),
            fhirGroupId: isSynthesized ? nil : linkId,
            isHidden: isHiddenDuringCapture()
        )
    }
    
    /// Converts a FHIR QuestionnaireItem into a Task (within a Section) within a Grove Questionnaire.
    ///
    /// - invariant: If this `QuestionnaireItem` is a `group`, is must not be a top-level item (in that case, ``toSection(using:)`` must be used instead).
    fileprivate func toTasks(
        using context: ConversionContext
    ) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> [GroveQuestionnaire.Questionnaire.Task] {
        guard let itemType = type.value else {
            throw .other("QuestionnaireItem is missing 'type'")
        }
        switch itemType {
        case .group:
            guard let nestedItems = self.item, !nestedItems.isEmpty else {
                return []
            }
            let group = try taskGroup(using: context)
            let itemContext = ConversionContext(
                options: context.options,
                clock: context.clock,
                questionnaire: context.questionnaire,
                engine: context.engine,
                groupPath: context.groupPath + [group],
                parentTaskId: context.parentTaskId,
                linkIds: context.linkIds
            )
            return try nestedItems.flatMap2 { item throws(ConversionError) in
                try item.toTasks(using: itemContext)
            }
        // swiftlint:disable:next line_length
        case .display, .boolean, .decimal, .integer, .date, .dateTime, .time, .string, .text, .url, .choice, .openChoice, .attachment, .reference, .quantity, .question:
            return try toQuestionTasks(ofType: itemType, using: context)
        }
    }

    /// Non-top-level groups are flattened into a series of tasks for display purposes;
    /// the group itself is recorded on each task's groupPath, carrying the title and
    /// condition that let the export and the response emitter restore the hierarchy.
    @inline(never)
    private func taskGroup(
        using context: ConversionContext
    ) throws(ConversionError) -> GroveQuestionnaire.Questionnaire.Task.Group {
        GroveQuestionnaire.Questionnaire.Task.Group(
            id: try getLinkId(),
            title: .init(self.text) ?? "",
            shortTitle: shortText(),
            condition: try ownCondition(using: context),
            codes: itemCodes(),
            observationExtraction: try .init(self),
            isHidden: isHiddenDuringCapture()
        )
    }

    /// The task for a non-group item, followed by the tasks of the items nested beneath it.
    ///
    /// This function calls itself for each level of nesting, so the many values that only the task needs stay on the stack of
    /// ``questionTask(ofType:using:)``, which returns before the next level.
    private func toQuestionTasks(
        ofType itemType: ModelsR4.QuestionnaireItemType,
        using context: ConversionContext
    ) throws(ConversionError) -> [GroveQuestionnaire.Questionnaire.Task] {
        let task = try questionTask(ofType: itemType, using: context)
        let foldsHelp = foldsHelp(using: context)
        guard itemType != .display, let nestedItems = item?.filter({ !foldsHelp || !$0.isUnconditionalHelp() }), !nestedItems.isEmpty else {
            return [task]
        }
        return try [task] + nestedTasks(of: nestedItems, under: task, using: context)
    }

    /// The task for a non-group item, without the items nested beneath it.
    @inline(never)
    private func questionTask(
        ofType itemType: ModelsR4.QuestionnaireItemType,
        using context: ConversionContext
    ) throws(ConversionError) -> GroveQuestionnaire.Questionnaire.Task {
        let kind = try toTaskKind(using: context)
        let condition = try ownCondition(using: context)
        let media = try itemMedia(for: kind)
        var task = GroveQuestionnaire.Questionnaire.Task(
            id: try self.getLinkId(),
            title: itemType == .display ? "" : .init(self.text) ?? "",
            markdownText: .init(renderingMarkdown),
            prefix: .init(self.prefix),
            shortTitle: shortText(),
            footer: .init(supportLinkFooter()),
            media: media,
            kind: kind,
            isOptional: !(self.required?.value?.bool ?? false), // FHIR defines the default of `required` as false.
            enabledCondition: condition,
            isReadOnly: self.readOnly?.value?.bool ?? false,
            isHidden: isHiddenDuringCapture(),
            initialValue: try initialResponseValue(for: kind, in: context.clock.timeZone),
            initialExpression: try sdcExpression(SDCExpressionURLs.initial),
            calculatedExpression: try sdcExpression(SDCExpressionURLs.calculated),
            variables: try sdcVariables(),
            constraints: try targetConstraints(),
            codes: itemCodes(),
            definition: self.definition?.value?.url,
            observationExtraction: try .init(self),
            groupPath: context.groupPath,
            parentTaskId: context.parentTaskId
        )
        if task.initialValue == nil, let initialExpression = task.initialExpression {
            guard let engine = context.engine else {
                throw .other("Item '\(task.id)' declares initialExpression but no expression engine is available")
            }
            do {
                task.initialValue = try engine.evaluateInitialValue(initialExpression, for: task, at: context.clock)
            } catch {
                throw .other("initialExpression on item '\(task.id)' failed: \(error)")
            }
        }
        // Nested help without a condition of its own is guidance for THIS question, not a standalone item;
        // surface it as the task's footer.
        let helpItems = itemType == .display || !foldsHelp(using: context) ? [] : item?.filter { $0.isUnconditionalHelp() } ?? []
        if !helpItems.isEmpty {
            let helpTexts = helpItems.compactMap { GroveQuestionnaire.Questionnaire.LocalizedText($0.text) }
            let footers = task.footer.base.isEmpty ? helpTexts : helpTexts + [task.footer]
            task.footer = .joined(footers, separator: "\n")
        }
        return task
    }

    /// Whether the item is a display with the item control `help` of the FHIR item control code system, which the guide
    /// defines as help text. `help-button` is no code of that system.
    private func isHelp() -> Bool {
        guard type.value == .display,
              let control = extensions(for: FHIRPrimitive(FHIRURI(stringLiteral: PairRules.URL.itemControl))).first,
              case let .codeableConcept(concept) = control.value,
              let coding = concept.coding?.first else {
            return false
        }
        return coding.system?.value?.url.absoluteString == PairRules.URL.itemControlSystem && coding.code?.value?.string == "help"
    }

    /// Whether the unconditional help beneath the item becomes its footer. The footer is exported as a help item with the
    /// linkId `<linkId>-help`, which the questionnaire's check reserves as it compares identifiers, also in another Unicode
    /// normalization; so help stays an item when another item has that linkId, unless it is the help item itself, with
    /// exactly that linkId.
    private func foldsHelp(using context: ConversionContext) -> Bool {
        guard let linkId = linkId.value?.string else {
            return false
        }
        let generated = "\(linkId)-help"
        guard context.linkIds.contains(generated) else {
            return true
        }
        return item?.contains { $0.isUnconditionalHelp() && $0.linkId.value?.string.utf8.elementsEqual(generated.utf8) == true } == true
    }

    /// Whether the item is help for its question without a condition of its own. A footer is always shown with its question,
    /// so help with a condition stays an item, which the condition can hide, and so does help marked as hidden.
    private func isUnconditionalHelp() -> Bool {
        isHelp() && !isHiddenDuringCapture() && enableWhen?.isEmpty != false
            && extensions(for: FHIRPrimitive(FHIRURI(stringLiteral: SDCExpressionURLs.enableWhen))).isEmpty
    }

    /// The item's own `enableWhen`, or its SDC `enableWhenExpression`. An `enableWhenExpression` without expression text
    /// leaves the enablement unknown, so the import refuses it.
    private func ownCondition(
        using context: ConversionContext
    ) throws(ConversionError) -> GroveQuestionnaire.Questionnaire.Condition {
        guard let enableExpression = try sdcExpression(SDCExpressionURLs.enableWhen) else {
            guard extensions(for: FHIRPrimitive(FHIRURI(stringLiteral: SDCExpressionURLs.enableWhen))).isEmpty else {
                throw .other("Item '\(try getLinkId())' has an enableWhenExpression without expression text")
            }
            return try .init(self, using: context)
        }
        guard enableWhen?.isEmpty ?? true else {
            // SDC: enableWhenExpression may only be used in the absence of enableWhen.
            throw .other("Item '\(try getLinkId())' has both enableWhen and enableWhenExpression")
        }
        return .expression(enableExpression)
    }

    /// The image or other attachment the item is rendered with, taken from SDC `itemMedia`.
    private func itemMedia(
        for kind: GroveQuestionnaire.Questionnaire.Task.Kind
    ) throws(ConversionError) -> GroveQuestionnaire.Questionnaire.Task.Media? {
        guard case .attachment(let attachment)? = extensions(
            for: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-itemMedia"
        ).first?.value else {
            return nil
        }
        guard let base64 = attachment.data?.value?.dataString, let data = Data(base64Encoded: base64),
              let contentType = attachment.contentType?.value?.string else {
            throw .other("itemMedia on '\(try getLinkId())' must carry inline data and a contentType")
        }
        guard !kind.is(AnnotateImageQuestionKind.self) else {
            // The annotate-image kind draws on the itemMedia image itself; rendering it a
            // second time as decoration would show the body map twice.
            return nil
        }
        return .init(data: data, contentType: contentType, altText: .init(attachment.title))
    }

    private func supportLinkFooter() -> String {
        guard case .uri(let supportLink)? = extensions(
            for: "http://hl7.org/fhir/StructureDefinition/questionnaire-supportLink"
        ).first?.value, let url = supportLink.value?.url else {
            return ""
        }
        return "[More Information](\(url.absoluteString))"
    }

    /// Whether the item is marked as hidden, or its SDC `usageMode` shows it only when a response is reviewed.
    private func isHiddenDuringCapture() -> Bool {
        guard !self.hidden else {
            return true
        }
        guard case .code(let usageMode)? = extensions(
            for: "http://hl7.org/fhir/StructureDefinition/questionnaire-usageMode"
        ).first?.value, let mode = usageMode.value?.string else {
            return false
        }
        return mode == "display" || mode == "display-non-empty"
    }

    /// The tasks of the items beneath a question, which are shown once the question has an answer. A display is shown with
    /// the question while its own conditions hold, also before an answer. A generated QuestionnaireResponse nests the
    /// answers of these tasks beneath the question's answer.
    private func nestedTasks(
        of items: [ModelsR4.QuestionnaireItem],
        under task: GroveQuestionnaire.Questionnaire.Task,
        using context: ConversionContext
    ) throws(ConversionError) -> [GroveQuestionnaire.Questionnaire.Task] {
        let itemContext = ConversionContext(
            options: context.options,
            clock: context.clock,
            questionnaire: context.questionnaire,
            engine: context.engine,
            groupPath: context.groupPath,
            parentTaskId: task.id,
            linkIds: context.linkIds
        )
        return try items.flatMap2 { item throws(ConversionError) in
            try item.toTasks(using: itemContext)
        }
    }

    fileprivate func toTaskKind( // swiftlint:disable:this cyclomatic_complexity function_body_length
        using context: ConversionContext
    ) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> GroveQuestionnaire.Questionnaire.Task.Kind {
        guard let itemType = type.value else {
            throw .other("QuestionnaireItem is missing 'type'")
        }
        switch itemType {
        case .group:
            throw .other("Attempted to request '\(GroveQuestionnaire.Questionnaire.Task.Kind.self)' for questionnaire item of type '\(itemType)'")
        case .display:
            guard let text = GroveQuestionnaire.Questionnaire.LocalizedText(text) else {
                throw .other("QuestionnaireItem of type display is missing 'text'")
            }
            switch itemControl {
            case .none:
                return .instructional(text)
            case .some:
                if let custom = try toCustomTaskKind(using: context) {
                    return custom
                }
                // SDC: itemControl is a rendering hint; unsupporting renderers fall back.
                return .instructional(text)
            }
        case .question:
            throw .other("Invalid question type 'question'")
        case .boolean:
            switch itemControl {
            case .none:
                return .boolean
            case .some:
                if let custom = try toCustomTaskKind(using: context) {
                    return custom
                }
                return .boolean
            }
        case .decimal, .integer, .quantity:
            let inputMode: GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig.InputMode
            switch itemControl {
            case "slider":
                inputMode = if let sliderStepValue {
                    .slider(stepValue: sliderStepValue.doubleValue)
                } else {
                    .numberPad(itemType == .integer ? .integer : .decimal)
                }
            case .none:
                inputMode = .numberPad(itemType == .integer ? .integer : .decimal)
            case .some:
                if let custom = try toCustomTaskKind(using: context) {
                    return custom
                }
                inputMode = .numberPad(itemType == .integer ? .integer : .decimal)
            }
            let unitCoding = self.unitCoding
            // questionnaire-unitOption codings (plus a contained unitValueSet) let the
            // participant choose the unit they answer in.
            var unitOptions: [GroveQuestionnaire.Questionnaire.Task.Kind.NumericTaskConfig.UnitOption] = []
            for ext in extensions(for: "http://hl7.org/fhir/StructureDefinition/questionnaire-unitOption") {
                guard case .coding(let coding) = ext.value, let code = coding.code?.value?.string else {
                    throw .other("unitOption without a coded unit")
                }
                unitOptions.append(.init(
                    display: .init(coding.display) ?? .init(code),
                    system: coding.system?.value?.url,
                    code: code
                ))
            }
            if case .canonical(let canonical)? = extensions(
                for: "http://hl7.org/fhir/StructureDefinition/questionnaire-unitValueSet"
            ).first?.value, let reference = canonical.value?.url.absoluteString, reference.starts(with: "#") {
                let valueSet = context.questionnaire.getContainedValueSets().first { "#\($0.id?.value?.string ?? "")" == reference }
                for include in valueSet?.compose?.include ?? [] {
                    for concept in include.concept ?? [] {
                        guard let code = concept.code.value?.string else {
                            continue
                        }
                        unitOptions.append(.init(
                            display: .init(concept.display) ?? .init(code),
                            system: include.system?.value?.url,
                            code: code
                        ))
                    }
                }
            }
            // A quantity item with one unitOption is a fixed-unit question. Preserve
            // that coding in the model so its response can emit a coded Quantity.
            let fixedQuantityUnit = itemType == .quantity && unitOptions.count == 1 ? unitOptions.first : nil
            for url in [PairRules.URL.minQuantity, PairRules.URL.maxQuantity] {
                let bounds = extensions(for: FHIRPrimitive(FHIRURI(stringLiteral: url)))
                if bounds.contains(where: { if case .quantity(let bound) = $0.value { bound.comparator != nil } else { false } }) {
                    throw .quantityBoundWithComparator(taskLinkId: linkId.value?.string ?? "")
                }
            }
            let minimumValue: NSNumber?
            let maximumValue: NSNumber?
            do {
                minimumValue = try minValue
                maximumValue = try maxValue
            } catch {
                throw .other("Invalid numeric answer bound: \(error)")
            }
            return .numeric(.init(
                inputMode: inputMode,
                minimum: minimumValue?.doubleValue,
                maximum: maximumValue?.doubleValue,
                maxDecimalPlaces: self.maximumDecimalPlaces?.uintValue,
                unit: .init(unitCoding?.display) ?? unit.map { .init($0) } ?? fixedQuantityUnit?.display ?? unitOptions.first?.display ?? "",
                unitSystem: unitCoding?.system?.value?.url ?? fixedQuantityUnit?.system,
                unitCode: unitCoding?.code?.value?.string ?? fixedQuantityUnit?.code,
                valueKind: {
                    switch itemType {
                    case .integer: .integer
                    case .quantity: .quantity
                    default: .decimal
                    }
                }(),
                unitOptions: unitOptions
            ))
        case .date:
            return try toDateTimeTaskKind(style: .dateOnly, using: context)
        case .time:
            return try toDateTimeTaskKind(style: .timeOnly, using: context)
        case .dateTime:
            return try toDateTimeTaskKind(style: .dateAndTime, using: context)
        case .string, .text, .url:
            switch itemControl {
            case .some:
                if let custom = try toCustomTaskKind(using: context) {
                    return custom
                }
            case .none:
                break
            }
            // The conversion surface maps only the standards-defined SDC keyboard hint.
            var keyboard: GroveQuestionnaire.Questionnaire.Task.Kind.FreeTextConfig.KeyboardHint?
            switch extensions(for: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-keyboard").first?.value {
            case .coding(let coding):
                // SDC types the value as a Coding; the other two are lenient fallbacks.
                keyboard = (coding.code?.value?.string).flatMap { .init(rawValue: $0) }
            case .codeableConcept(let concept):
                keyboard = (concept.coding?.first?.code?.value?.string).flatMap { .init(rawValue: $0) }
            case .code(let code):
                keyboard = (code.value?.string).flatMap { .init(rawValue: $0) }
            default:
                keyboard = nil
            }
            let validationRegex: NSRegularExpression?
            do {
                validationRegex = try self.validationRegularExpression
            } catch let error as QuestionnaireItemRegexError {
                let itemID = linkId.value?.string ?? "<missing-linkId>"
                throw .other("Invalid regex constraint on QuestionnaireItem '\(itemID)': \(error.message)")
            } catch {
                let itemID = linkId.value?.string ?? "<missing-linkId>"
                throw .other("Invalid regex constraint on QuestionnaireItem '\(itemID)'")
            }
            return .freeText(.init(
                minLength: self.extensions(for: "http://hl7.org/fhir/StructureDefinition/minLength").first?.value?.intValue,
                maxLength: { () -> Int? in
                    if let value = self.maxLength?.value?.integer {
                        Int(value)
                    } else {
                        self.extensions(for: "http://hl7.org/fhir/StructureDefinition/maxLength").first?.value?.intValue
                    }
                }(),
                regex: validationRegex,
                disableAutocorrection: itemType == .url,
                expectsURL: itemType == .url,
                keyboard: itemType == .url ? .url : keyboard,
                isMultiline: itemType == .text
            ))
        case .choice, .openChoice:
            var presentation = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Presentation.list
            switch itemControl {
            case "check-box", "radio-button":
                // Both are the standard list; multi-select comes from `repeats` alone.
                break
            case "drop-down":
                presentation = .dropDown
            case "autocomplete":
                presentation = .autocomplete
            case .some:
                if let custom = try toCustomTaskKind(using: context) {
                    return custom
                }
            case .none:
                break
            }
            var options: [GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option] = []
            // Options can come from an answerValueSet — contained (`#id`) or resolved by the
            // app-supplied registry — preferring a pre-computed expansion over compose.
            if let answerValueSetURL = answerValueSet?.value?.url.absoluteString {
                let valueSet: ModelsR4.ValueSet?
                if answerValueSetURL.starts(with: "#") {
                    valueSet = context.questionnaire.getContainedValueSets().first {
                        "#\($0.id?.value?.string ?? "")" == answerValueSetURL
                    }
                } else if let url = URL(string: answerValueSetURL), let resolved = context.options.resolveValueSet?(url) {
                    valueSet = resolved
                } else {
                    throw .other("Unresolvable answerValueSet '\(answerValueSetURL)': supply it via ConversionOptions.resolveValueSet")
                }
                guard let valueSet else {
                    throw .other("Unable to find answer options")
                }
                options += try valueSet.choiceOptions()
            } else {
                // If the `QuestionnaireItem` has `answerOptions` defined instead, extract these options
                // and convert them to `Questionnaire.Task.Kind.ChoiceConfig.Option`s
                guard let answerOptions = answerOption else {
                    throw .other("Missing answerOption")
                }
                for option in answerOptions {
                    // questionnaire-optionPrefix ("A.", "B.") joins the displayed title.
                    var prefix: GroveQuestionnaire.Questionnaire.LocalizedText?
                    if case .string(let value)? = option.extensions(
                        for: "http://hl7.org/fhir/StructureDefinition/questionnaire-optionPrefix"
                    ).first?.value {
                        prefix = .init(value)
                    }
                    func title(_ display: GroveQuestionnaire.Questionnaire.LocalizedText) -> GroveQuestionnaire.Questionnaire.LocalizedText {
                        prefix.map { .joined([$0, display], separator: " ") } ?? display
                    }
                    let id = option.value.importedOptionId ?? ""
                    switch option.value {
                    case .coding(let coding):
                        guard let code = coding.code?.value?.string else {
                            throw .other("Invalid coding value for answer option")
                        }
                        let system = coding.system?.value?.url
                        options.append(.init(
                            id: id,
                            title: title(.init(coding.display) ?? .init(code)),
                            subtitle: "", // could supply this via an extension
                            fhirCoding: .init(system: system, code: code),
                            // the weight may sit on the answerOption element or on its coding
                            weight: option.itemWeight ?? coding.itemWeight,
                            isExclusive: option.isExclusiveOption
                        ))
                    case .string(let value):
                        guard let string = value.value?.string else {
                            throw .other("Invalid string value for answer option")
                        }
                        // The base value is the answer a response stores; a translation only changes what is displayed.
                        options.append(.init(id: id, title: title(.init(string, translations: value.translations)), answerValue: .string(string)))
                    case .integer(let value):
                        guard let integer = value.value?.integer else {
                            throw .other("Invalid integer value for answer option")
                        }
                        options.append(.init(id: id, title: title(.init("\(integer)")), answerValue: .integer(Int(integer))))
                    case .date(let value):
                        guard let date = value.value else {
                            throw .other("Invalid date value for answer option")
                        }
                        let components = DateComponents(
                            year: date.year,
                            month: date.month.map(numericCast),
                            day: date.day.map(numericCast)
                        )
                        options.append(.init(id: id, title: title(.init(date.description)), answerValue: .date(components)))
                    case .time(let value):
                        guard let time = value.value else {
                            throw .other("Invalid time value for answer option")
                        }
                        let components = DateComponents(
                            hour: numericCast(time.hour),
                            minute: numericCast(time.minute),
                            second: time.wholeSeconds,
                            nanosecond: time.nanoseconds
                        )
                        options.append(.init(id: id, title: title(.init(time.description)), answerValue: .time(components)))
                    case .reference:
                        throw .other("Unsupported choice option value: \(option.value).")
                    }
                }
            }
            // Distinct answers can be given the same id, such as a code with a system and its token as a code without one;
            // a selection could then not name either. The same answer listed twice is selected by its first option.
            var answers: [ExactText: Option] = [:]
            for option in options {
                if let first = answers[ExactText(option.id)] {
                    guard first.fhirCoding == option.fhirCoding, first.answerValue == option.answerValue else {
                        throw .other("Two answer options of item '\((try? getLinkId()) ?? "?")' have the id '\(option.id)'")
                    }
                } else {
                    answers[ExactText(option.id)] = option
                }
            }
            let orientation: GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Orientation
            if case .code(let code)? = extensions(
                for: "http://hl7.org/fhir/StructureDefinition/questionnaire-choiceOrientation"
            ).first?.value, code.value?.string == "horizontal" {
                orientation = .horizontal
            } else {
                orientation = .vertical
            }
            var openLabel: GroveQuestionnaire.Questionnaire.LocalizedText?
            if case .string(let label)? = extensions(
                for: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-openLabel"
            ).first?.value {
                openLabel = .init(label)
            }
            return .choice(.init(
                options: options,
                hasFreeTextOtherOption: itemType == .openChoice,
                freeTextOtherOptionLabel: openLabel,
                allowsMultipleSelection: repeats == true,
                presentation: presentation,
                orientation: orientation,
                minSelections: repeats == true
                    ? self.extensions(for: "http://hl7.org/fhir/StructureDefinition/questionnaire-minOccurs").first?.value?.intValue
                    : nil,
                maxSelections: repeats == true
                    ? self.extensions(for: "http://hl7.org/fhir/StructureDefinition/questionnaire-maxOccurs").first?.value?.intValue
                    : nil
            ))
        case .attachment:
            switch itemControl {
            case .some:
                if let custom = try toCustomTaskKind(using: context) {
                    return custom
                }
                fallthrough
            default:
                return .fileAttachment(.init(
                    contentTypes: self.extensions(for: "http://hl7.org/fhir/StructureDefinition/mimeType").compactMapIntoSet { ext in
                        ext.value?.stringValue.map { MIMEType(rawValue: $0) }
                    },
                    maxSize: { () -> UInt64? in
                        if let value = self.extensions(for: "http://hl7.org/fhir/StructureDefinition/maxSize").first?.value?.intValue {
                            UInt64(exactly: value)
                        } else {
                            nil
                        }
                    }(),
                    // ISSUE this will likely lead to effectively all such questions NOT allowing multiple selection,
                    // since the `repeats` field is typically not used, and eg the phoenix builder only offers it when you know where to look...
                    allowsMultipleSelection: repeats == true
                ))
            }
        case .reference:
            throw .other("Unsupported question type '\(itemType)'")
        }
    }

    /// Reads an SDC expression-valued extension, enforcing the FHIRPath language guard.
    private func sdcExpression(_ url: String) throws(ConversionError) -> String? {
        guard let ext = extensions(for: FHIRPrimitive(FHIRURI(stringLiteral: url))).first else {
            return nil
        }
        guard case .expression(let expression) = ext.value else {
            throw .other("Extension '\(url)' must carry a valueExpression")
        }
        guard expression.language.value?.string == "text/fhirpath" else {
            // text/cql and x-fhir-query are out of scope; failing loudly beats mis-evaluating.
            throw .other("Unsupported Expression.language '\(expression.language.value?.string ?? "?")' — only text/fhirpath is supported")
        }
        return expression.expression?.value?.string
    }

    /// The codes identifying the question itself (`item.code`), carried through unchanged
    /// so a standardised instrument re-exports with the codes it was published with.
    fileprivate func itemCodes() -> [GroveQuestionnaire.Questionnaire.Task.Code] {
        (self.code ?? []).compactMap { .init($0) }
    }

    /// The item's authored current `targetConstraint` extensions.
    private func targetConstraints() throws(ConversionError) -> [GroveQuestionnaire.Questionnaire.Task.Constraint] {
        var constraints: [GroveQuestionnaire.Questionnaire.Task.Constraint] = []
        for ext in extensions(for: FHIRPrimitive(FHIRURI(stringLiteral: SDCExpressionURLs.targetConstraint))) {
            constraints.append(try toConstraint(ext))
        }
        return constraints
    }

    private func toConstraint(
        _ ext: ModelsR4.Extension
    ) throws(ConversionError) -> GroveQuestionnaire.Questionnaire.Task.Constraint {
        guard let expression = try constraintExpression(of: ext) else {
            throw .other("Constraint on item '\((try? getLinkId()) ?? "?")' is missing its expression")
        }
        let human: GroveQuestionnaire.Questionnaire.LocalizedText?
        switch ext.subExtension("human")?.value {
        case .string(let value):
            human = .init(value)
        default:
            human = nil
        }
        let severity: GroveQuestionnaire.Questionnaire.Task.Constraint.Severity
        if case .code(let code)? = ext.subExtension("severity")?.value, code.value?.string == "warning" {
            severity = .warning
        } else {
            severity = .error
        }
        let key: String? = switch ext.subExtension("key")?.value {
        case .id(let value), .string(let value):
            value.value?.string
        default:
            nil
        }
        return .init(
            expression: expression,
            humanDescription: human ?? "Invalid Input",
            severity: severity,
            key: key
        )
    }

    /// A constraint's FHIRPath expression.
    private func constraintExpression(of ext: ModelsR4.Extension) throws(ConversionError) -> String? {
        switch ext.subExtension("expression")?.value {
        case .expression(let value):
            guard value.language.value?.string == "text/fhirpath" else {
                throw .other("Unsupported constraint Expression.language — only text/fhirpath is supported")
            }
            return value.expression?.value?.string
        default:
            return nil
        }
    }

    /// The task's pre-populated starting value: `answerOption.initialSelected` for
    /// choice items, `item.initial` for everything else. A date and time reads in `timeZone`, the participant's.
    private func initialResponseValue(
        for kind: GroveQuestionnaire.Questionnaire.Task.Kind,
        in timeZone: TimeZone
    ) throws(ConversionError) -> QuestionnaireResponses.Response.Value? {
        if case .choice(let config) = kind.variant {
            return try initialChoiceResponseValue(for: config)
        }
        guard let initial = initial?.first?.value else {
            return nil
        }
        switch initial {
        case .boolean, .integer, .decimal, .quantity, .string, .uri:
            return initial.scalarResponseValue
        case .date, .dateTime, .time:
            return initial.dateResponseValue(in: timeZone)
        case .coding:
            // Handled in the choice branch above; a coding initial on a non-choice item is invalid.
            throw .other("initial coding on a non-choice item")
        case .attachment, .reference:
            throw .other("Unsupported initial value type on item '\((try? getLinkId()) ?? "?")'")
        }
    }

    /// The options a choice task starts out with, from `answerOption.initialSelected` and
    /// any coded `item.initial`.
    private func initialChoiceResponseValue(
        for config: GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig
    ) throws(ConversionError) -> QuestionnaireResponses.Response.Value? {
        // answerOption maps 1:1 onto config.options for answerOption-built items.
        var selected: Set<String> = []
        for (index, option) in (answerOption ?? []).enumerated()
        where option.initialSelected?.value?.bool == true && config.options.indices.contains(index) {
            selected.insert(config.options[index].id)
        }
        let codings = ChoiceOptionResolver.Codings(config.options)
        for initial in initial ?? [] {
            if case .coding(let coding) = initial.value, let code = coding.code?.value?.string {
                do {
                    guard let match = try codings.option(system: coding.system?.value?.url, code: code) else {
                        throw ConversionError.other("Initial Coding '\(code)' is not one of the item's answer options")
                    }
                    selected.insert(match.id)
                } catch let error as ConversionError {
                    throw error
                } catch {
                    throw .other("Initial Coding '\(code)' cannot be resolved: \(error)")
                }
            }
        }
        return selected.isEmpty ? nil : .choice(.init(selectedOptions: selected))
    }

    /// The style comes from the caller's `type` match, so every item type maps to exactly one.
    private func toDateTimeTaskKind(
        style: GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style,
        using context: ConversionContext
    ) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> GroveQuestionnaire.Questionnaire.Task.Kind {
        if itemControl != nil, let custom = try toCustomTaskKind(using: context) {
            return custom
        }
        do {
            return .dateTime(.init(
                style: style,
                minValue: try minDateValue(at: context.clock),
                maxValue: try maxDateValue(at: context.clock)
            ))
        } catch {
            throw .other("Invalid temporal answer bound: \(error)")
        }
    }

    /// Attempts to match this item against a registered custom question kind.
    ///
    /// Returns `nil` when no registered kind recognizes the item — SDC defines
    /// `itemControl` as a rendering hint, so unrecognized controls fall back to the
    /// standard widget for the item's type instead of failing the conversion.
    /// Errors thrown by a kind that DID recognize the item (malformed configuration)
    /// still propagate.
    private func toCustomTaskKind(
        using context: ConversionContext
    ) throws(GroveQuestionnaire.Questionnaire.ConversionError) -> GroveQuestionnaire.Questionnaire.Task.Kind? {
        for definition in context.options.knownQuestionKinds {
            guard let definition = definition as? any QuestionKindDefinitionWithFHIRDecodingSupport.Type else {
                continue
            }
            if let config = try definition.parse(self) {
                return .init(variant: .custom(questionKind: definition, config: config))
            }
        }
        return nil
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.ValueSet {
    /// Builds choice options from a ValueSet, preferring a pre-computed `expansion`
    /// over `compose` (which must enumerate concepts — filters need an expansion).
    fileprivate func choiceOptions() throws(ConversionError) -> [GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option] {
        var options: [GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option] = []
        if let contains = expansion?.contains, !contains.isEmpty {
            for entry in contains {
                guard let code = entry.code?.value?.string, let system = entry.system?.value?.url else {
                    throw .other("ValueSet expansion entry without system and code")
                }
                options.append(.init(
                    id: "\(system.absoluteString)|\(Option.token(code))",
                    title: .init(entry.display) ?? .init(code),
                    subtitle: "",
                    fhirCoding: .init(system: system, code: code),
                    weight: entry.itemWeight
                ))
            }
            return options
        }
        guard let includes = compose?.include, !includes.isEmpty else {
            throw .other("Unable to find answer options")
        }
        // Every compose.include contributes options; dropping any would silently
        // truncate the author's option list.
        for include in includes {
            guard let system = include.system?.value?.url else {
                throw .other("answerValueSet include without a system is not supported")
            }
            guard let concepts = include.concept, !concepts.isEmpty else {
                throw .other("answerValueSet include without enumerated concepts is not supported (ship an expansion instead)")
            }
            for option in concepts {
                guard let code = option.code.value?.string else {
                    throw .other("Invalid Concept in answer option")
                }
                options.append(.init(
                    id: "\(system.absoluteString)|\(Option.token(code))",
                    title: .init(option.display) ?? .init(code),
                    subtitle: "", // could supply this via an extension
                    fhirCoding: .init(system: system, code: code),
                    weight: option.itemWeight
                ))
            }
        }
        return options
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireItemInitial.ValueX {
    /// The response value of a numeric, boolean or textual `initial[x]`; `nil` for the other kinds.
    fileprivate var scalarResponseValue: QuestionnaireResponses.Response.Value? {
        switch self {
        case .boolean(let value):
            (value.value?.bool).map { .bool($0) }
        case .integer(let value):
            (value.value?.integer).map { .number(Double($0)) }
        case .decimal(let value):
            (value.value?.decimal.doubleValue).map { .number($0) }
        case .quantity(let value):
            (value.value?.value?.decimal.doubleValue).map { .number($0) }
        case .string(let value):
            (value.value?.string).map { .string($0) }
        case .uri(let value):
            (value.value?.url.absoluteString).map { .string($0) }
        default:
            nil
        }
    }

    /// The response value of a `date`, `dateTime` or `time` `initial[x]`; `nil` for the other kinds.
    ///
    /// A date and time names an instant through its offset; the answer reads that instant in `timeZone`.
    fileprivate func dateResponseValue(in timeZone: TimeZone) -> QuestionnaireResponses.Response.Value? {
        switch self {
        case .date(let value):
            guard let date = value.value else {
                return nil
            }
            return .date(DateComponents(year: date.year, month: date.month.map(numericCast), day: date.day.map(numericCast)))
        case .dateTime(let value):
            guard let dateTime = value.value else {
                return nil
            }
            if dateTime.time != nil, dateTime.timeZone != nil, let instant = try? dateTime.asNSDate() {
                return .date(GroveQuestionnaire.Questionnaire.Task.Kind.DateTimeConfig.Style.dateAndTime.answer(for: instant, in: timeZone))
            }
            return .date(DateComponents(
                year: dateTime.date.year,
                month: dateTime.date.month.map(numericCast),
                day: dateTime.date.day.map(numericCast),
                hour: (dateTime.time?.hour).map(numericCast),
                minute: (dateTime.time?.minute).map(numericCast),
                second: dateTime.time?.wholeSeconds,
                nanosecond: dateTime.time?.nanoseconds
            ))
        case .time(let value):
            guard let time = value.value else {
                return nil
            }
            return .date(DateComponents(
                hour: numericCast(time.hour),
                minute: numericCast(time.minute),
                second: time.wholeSeconds,
                nanosecond: time.nanoseconds
            ))
        default:
            return nil
        }
    }
}


extension ModelsR4.Extension {
    /// The nested extension carrying `url`, as used by the complex extensions.
    fileprivate func subExtension(_ url: String) -> ModelsR4.Extension? {
        self.extension?.first { $0.url.value?.url.absoluteString == url }
    }
}


extension ModelsR4.Extension.ValueX {
    var stringValue: String? {
        switch self {
        case .string(let value):
            value.value?.string
        case .code(let value):
            // The core mimeType extension carries a valueCode; accept it alongside the
            // lenient string form.
            value.value?.string
        default:
            nil
        }
    }

    var intValue: Int? {
        switch self {
        case .integer(let value):
            (value.value?.integer).map { Int($0) }
        case .decimal(let value):
            // The core maxSize extension carries a valueDecimal; accept whole values.
            (value.value?.decimal).flatMap { Int(exactly: NSDecimalNumber(decimal: $0)) }
        default:
            nil
        }
    }
    
    /// The value's `CodeableConcept` value, if applicable.
    var codeableConceptValue: ModelsR4.CodeableConcept? {
        switch self {
        case .codeableConcept(let concept):
            concept
        default:
            nil
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireItem {
    /// The Markdown equivalent `rendering-markdown` supplies for the item's text.
    fileprivate var renderingMarkdown: FHIRPrimitive<ModelsR4.FHIRString>? {
        guard case .markdown(let markdown)? = text?.extension?.first(where: {
            $0.url.value?.url.absoluteString == renderingMarkdownURL
        })?.value else {
            return nil
        }
        return markdown
    }

    fileprivate func getLinkId() throws(ConversionError) -> String {
        guard let linkId = self.linkId.value?.string else {
            throw .other("QuestionnaireItem is missing 'linkId'")
        }
        return linkId
    }

    fileprivate func shortText() -> GroveQuestionnaire.Questionnaire.LocalizedText? {
        guard case .string(let short)? = extensions(
            for: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-shortText"
        ).first?.value else {
            return nil
        }
        return .init(short)
    }

    /// This item's linkId together with those of its descendants, i.e. the scope a `variable`
    /// declared on this item is visible in.
    fileprivate func linkIdsIncludingDescendants() -> Set<String> {
        var ids: Set<String> = []
        if let linkId = self.linkId.value?.string {
            ids.insert(linkId)
        }
        for child in item ?? [] {
            ids.formUnion(child.linkIdsIncludingDescendants())
        }
        return ids
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Condition {
    fileprivate init(
        _ item: ModelsR4.QuestionnaireItem,
        using context: ConversionContext
    ) throws(ConversionError) {
        guard let enableWhen = item.enableWhen, !enableWhen.isEmpty else {
            self = .none
            return
        }
        let behaviour = item.enableBehavior?.value ?? .all
        let elements = try enableWhen.mapIntoSet { enableWhen throws(ConversionError) in
            try Self(enableWhen, using: context)
        }
        switch behaviour {
        case .all:
            self = .all(elements)
        case .any:
            self = .any(elements)
        }
    }
    
    fileprivate init( // swiftlint:disable:this function_body_length cyclomatic_complexity
        _ enableWhen: ModelsR4.QuestionnaireItemEnableWhen,
        using _: ConversionContext
    ) throws(ConversionError) {
        guard let questionLinkId = enableWhen.question.value?.string else {
            throw .other("EnableWhen is missing question linkId")
        }
        guard let enableWhenOperator = enableWhen.operator.value else {
            throw .other("EnableWhen is missing operator")
        }
        switch enableWhenOperator {
        case .exists:
            switch enableWhen.answer {
            case .boolean(let value):
                guard let value = value.value?.bool else {
                    throw .other("EnableWhen is boolean value")
                }
                if value {
                    self = .hasResponse(taskId: questionLinkId)
                } else {
                    self = .not(.hasResponse(taskId: questionLinkId))
                }
            default:
                throw .other("EnableWhen with exists operation must have boolean value")
            }
        case .equal:
            self = .responseValueComparison(
                taskId: questionLinkId,
                operator: .equal,
                value: try enableWhen.answer.toConditionValue()
            )
        case .notEqual:
            self = .responseValueComparison(
                taskId: questionLinkId,
                operator: .notEqual,
                value: try enableWhen.answer.toConditionValue()
            )
        case .greaterThan:
            self = .responseValueComparison(
                taskId: questionLinkId,
                operator: .greaterThan,
                value: try enableWhen.answer.toConditionValue()
            )
        case .lessThan:
            self = .responseValueComparison(
                taskId: questionLinkId,
                operator: .lessThan,
                value: try enableWhen.answer.toConditionValue()
            )
        case .greaterThanOrEqual:
            self = .responseValueComparison(
                taskId: questionLinkId,
                operator: .greaterThanOrEqual,
                value: try enableWhen.answer.toConditionValue()
            )
        case .lessThanOrEqual:
            self = .responseValueComparison(
                taskId: questionLinkId,
                operator: .lessThanOrEqual,
                value: try enableWhen.answer.toConditionValue()
            )
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireItemEnableWhen.AnswerX {
    private static func unwrap<T>(_ value: T?) throws(ConversionError) -> T {
        if let value {
            return value
        } else {
            throw .other("\(Self.self) is missing value")
        }
    }

    fileprivate func toConditionValue() throws(ConversionError) -> GroveQuestionnaire.Questionnaire.Condition.Value {
        switch self {
        case .boolean(let value):
            return .bool(try Self.unwrap(value.value?.bool))
        case .coding(let value):
            // As written: it matches only an answer with the same system and code, and a coding without a system only an
            // answer without one.
            return .coding(system: value.system?.value?.url.absoluteString, code: try Self.unwrap(value.code?.value?.string))
        case .date, .time, .dateTime:
            return .temporal(try temporalValue())
        case .decimal(let value):
            return .decimal(try Self.unwrap(value.value?.decimal))
        case .integer(let value):
            return .integer(Int(try Self.unwrap(value.value?.integer)))
        case .quantity(let quantity):
            // The unit identity as written; units are not converted.
            return .quantity(
                value: try Self.unwrap(quantity.value?.value?.decimal),
                system: quantity.system?.value?.url,
                code: quantity.code?.value?.string,
                unit: quantity.unit?.value?.string
            )
        case .reference(let value):
            throw .other("Unsupported comparison value '\(value)'")
        case .string(let value):
            return .string(try Self.unwrap(value.value?.string))
        }
    }

    /// The value of a `date`, `time` or `dateTime` answer, with the digits of its fraction as written.
    private func temporalValue() throws(ConversionError) -> GroveQuestionnaire.Questionnaire.Condition.Temporal {
        typealias Temporal = GroveQuestionnaire.Questionnaire.Condition.Temporal
        let (type, fraction): (GroveQuestionnaire.Questionnaire.Condition.TemporalType, String?) = switch self {
        case .time(let value): (.time, value.value?.secondFraction)
        case .dateTime(let value): (.dateTime, value.value?.time?.secondFraction)
        default: (.date, nil)
        }
        let components = try Self.unwrap(dateComponents())
        guard let value = Temporal(type: type, components: components, secondFraction: fraction ?? "") else {
            throw .other("The \(type) of an enableWhen condition has no supported reading")
        }
        return value
    }

    /// The components of a `date`, `time` or `dateTime` answer; `nil` for the other kinds.
    private func dateComponents() -> DateComponents? {
        switch self {
        case .date(let value):
            guard let date = value.value else {
                return nil
            }
            return DateComponents(
                year: date.year,
                month: date.month.map(numericCast),
                day: date.day.map(numericCast)
            )
        case .time(let value):
            guard let time = value.value else {
                return nil
            }
            return DateComponents(
                hour: numericCast(time.hour),
                minute: numericCast(time.minute),
                second: time.wholeSeconds,
                nanosecond: time.nanoseconds
            )
        case .dateTime(let value):
            guard let value = value.value else {
                return nil
            }
            // The offset keeps the compared instant the one the condition names.
            return DateComponents(
                timeZone: value.time == nil ? nil : value.timeZone,
                year: value.date.year,
                month: value.date.month.map(numericCast),
                day: (value.date.day).map(numericCast),
                hour: (value.time?.hour).map(numericCast),
                minute: (value.time?.minute).map(numericCast),
                second: value.time?.wholeSeconds,
                nanosecond: value.time?.nanoseconds
            )
        default:
            return nil
        }
    }
}


// MARK: Utils

@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRTypeWithExtensions {
    /// Reads the supported FHIRPath form of the SDC `variable` extension while
    /// retaining its declaration order for lossless export.
    fileprivate func sdcVariables() throws(ConversionError) -> [GroveQuestionnaire.Questionnaire.ExpressionVariable] {
        var variables: [GroveQuestionnaire.Questionnaire.ExpressionVariable] = []
        for ext in extensions(for: "http://hl7.org/fhir/StructureDefinition/variable") {
            guard case .expression(let expression) = ext.value,
                  let name = expression.name?.value?.string,
                  let source = expression.expression?.value?.string else {
                throw ConversionError.other("Malformed variable extension")
            }
            guard expression.language.value?.string == "text/fhirpath" else {
                throw ConversionError.other(
                    "Unsupported Expression.language '\(expression.language.value?.string ?? "?")' — only text/fhirpath is supported"
                )
            }
            variables.append(.init(name: name, expression: source))
        }
        return variables
    }
}

extension Sequence {
    /// Same as Swift's `flatMap`, but it supports typed throws
    fileprivate func flatMap2<U, E>(_ transform: (Element) throws(E) -> some Sequence<U>) throws(E) -> [U] {
        var result: [U] = []
        for element in self {
            result.append(contentsOf: try transform(element))
        }
        return result
    }
}
