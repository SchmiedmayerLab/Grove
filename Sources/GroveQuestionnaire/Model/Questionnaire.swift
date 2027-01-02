//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
private import GroveFoundation


/// A questionnaire.
///
/// ## Overview
///
/// Questionnaires consist of a sequence of ``Section``s, each of which contains a list of ``Task``s.
/// A section is the unit a renderer pages through: `GroveQuestionnaireUI` shows each one as its own page.
///
/// ### Interoperability
///
/// The `Questionnaire` type is compatible with [FHIR R4 questionnaires](https://hl7.org/fhir/R4/questionnaire.html)
///
///
/// ## Topics
///
/// ### Initializers
/// - ``init(metadata:sections:)``
///
/// ### Limits
/// - ``maximumItemNesting``
///
/// ### Instance Properties
/// - ``id``
/// - ``metadata``
/// - ``sections``
///
/// ### Supporting Types
/// - ``Metadata``
/// - ``Section``
/// - ``Task``
@available(iOS 18, macOS 15, watchOS 11, *)
public struct Questionnaire: Hashable, Identifiable, Sendable {
    // NOTE that `Questionnaire` and its related types (Section, Task, etc) currently are **intentionally** not Codable;
    // the reason being that we will potentially make significant changes to the data structures here, which would break
    // the decoding of questionnaires encoded with older versions of the package.

    /// How many levels of items a questionnaire may nest, a top-level item being the first.
    ///
    /// Each group a task is placed in, each task it is nested beneath and each task whose follow-up it is adds a level, as
    /// does a section that is a FHIR group, such as one with a condition, so the FHIR export of every questionnaire that
    /// passes the check stays within the nesting the import reads. A questionnaire and its responses are read, changed and released by code that follows their
    /// nesting, so the limit bounds the stack this needs. It also keeps every exported response readable: FHIRModels
    /// decodes elements up to 64 steps beneath the resource, and each question beneath an answer takes four of them.
    public static var maximumItemNesting: Int { 12 }

    /// Questionnaire metadata.
    public let metadata: Metadata
    /// The questionnaire's content
    public let sections: [Section]
    /// Evaluates authored expressions (SDC FHIRPath) against the live responses.
    ///
    /// Wired up by the FHIR conversion layer when the source questionnaire uses
    /// expression-based features; excluded from equality and hashing.
    public var expressionEngine: (any QuestionnaireExpressionEngine)?
    /// The follow-up tasks of each task that has them, read once when the questionnaire is checked; everything reads them
    /// from here, so a custom kind whose list changes later changes nothing. Excluded from equality and hashing.
    private(set) var followUps: [Task.ID: [Task]] = [:]

    public var id: String {
        metadata.id
    }

    /// Creates a questionnaire that is known to pass the integrity check.
    ///
    /// The check covers unique identifiers, the placement of nested and follow-up tasks, the nesting limit
    /// ``maximumItemNesting``, conditions on instructional tasks, and date and time options and initial values FHIR can
    /// write; a questionnaire that fails it is a programmer error
    /// and traps. Use ``validated(metadata:sections:)`` for content assembled from data, such as an imported FHIR resource,
    /// which reports each ``IntegrityError`` instead.
    public init(metadata: Metadata, sections: [Section]) {
        self.init(unchecked: metadata, sections: sections)
        do {
            followUps = try validate()
        } catch {
            preconditionFailure(error.description)
        }
    }

    private init(unchecked metadata: Metadata, sections: [Section]) {
        self.metadata = metadata
        self.sections = sections
    }

    /// Creates a questionnaire from content that may fail the integrity check, reporting the
    /// ``IntegrityError`` instead of trapping on it.
    public static func validated(metadata: Metadata, sections: [Section]) throws(IntegrityError) -> Self {
        var questionnaire = Self(unchecked: metadata, sections: sections)
        questionnaire.followUps = try questionnaire.validate()
        return questionnaire
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.metadata == rhs.metadata && lhs.sections == rhs.sections
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(metadata)
        hasher.combine(sections)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire {
    /// A named FHIRPath expression made available to other questionnaire expressions
    /// through the SDC `variable` extension.
    public struct ExpressionVariable: Hashable, Sendable {
        /// The name used to reference the value from FHIRPath.
        public let name: String
        /// The FHIRPath expression that computes the value.
        public let expression: String

        /// Creates an SDC expression variable.
        public init(name: String, expression: String) {
            self.name = name
            self.expression = expression
        }
    }

    /// Finds the top-level task with the specified id, by its exact characters.
    func task(withId taskId: Task.ID) -> Task? {
        sections.lazy.flatMap(\.tasks).first { $0.id.utf8.elementsEqual(taskId.utf8) }
    }
    
    /// Obtains the (potentially nested) task at the specified path.
    ///
    /// If the path contains only a single element, this function behaves identical to ``task(withId:)``  and simply returns the top-level task with the specified identifier.
    /// If the path contains multiple elements, the nested task reached via the path is returned.
    /// If the path is invalid, this function returns `nil`.
    ///
    /// - Note: This function does not take a task's ``Task/enabledCondition`` into account;
    ///     it will unconditionally consider all tasks, even if one of the tasks in the path is currently disabled.
    ///
    /// - parameter path: A sequence of ``Task`` identifiers.
    func task(at path: some Sequence<Task.ID>) -> Task? {
        var iterator = path.makeIterator()
        guard var current = iterator.next().flatMap({ task(withId: $0) }) else {
            return nil
        }
        while let nextId = iterator.next() {
            guard let nextTask = followUpTasks(of: current).first(where: { $0.id.utf8.elementsEqual(nextId.utf8) }) else {
                return nil
            }
            current = nextTask
        }
        return current
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire {
    /// The questionnaire's publication lifecycle (FHIR `Questionnaire.status`).
    public enum PublicationLifecycle: String, Hashable, Sendable {
        case draft
        case active
        case retired
        case unknown
    }

    /// How the participant may move through the questionnaire (SDC `entryMode`).
    public enum EntryMode: String, Hashable, Sendable {
        /// Answers are entered in order and earlier answers cannot be revisited.
        case sequential
        /// Earlier answers may be revised, but items cannot be skipped ahead.
        case priorEdit = "prior-edit"
        /// Free navigation (the default).
        case random
    }

    public struct Metadata: Hashable, Sendable {
        /// The questionnaire's unique identifier.
        public let id: String
        /// The questionnaire's identifying URL, if applicable.
        public let url: URL?
        /// The questionnaire's business version (FHIR `Questionnaire.version`), if applicable.
        ///
        /// When present, generated `QuestionnaireResponse`s pin their `questionnaire`
        /// canonical to this version (`url|version`).
        public let version: String?
        /// The BCP 47 tag of the language the questionnaire's base text is written in (FHIR `Questionnaire.language`).
        ///
        /// Exporting the questionnaire, or a response to it, requires it.
        public let language: String?
        /// The questionnaire's user-displayed title.
        public let title: LocalizedText
        /// Natural-language description of the questionnaire.
        public let explainer: LocalizedText
        /// Why the questionnaire exists (FHIR `Questionnaire.purpose`).
        public let purpose: LocalizedText?
        /// The questionnaire's publication lifecycle.
        public let lifecycle: PublicationLifecycle
        /// The instrument's publisher, for attribution of licensed instruments.
        public let publisher: String?
        /// The instrument's copyright notice, for attribution of licensed instruments.
        public let copyright: String?
        /// Administration concerns surfaced during conversion (e.g. the questionnaire is
        /// outside its `effectivePeriod`, or is a draft). Apps decide whether to warn or refuse.
        public let administrationWarnings: [String]
        /// How the participant may move through the questionnaire.
        public let entryMode: EntryMode
        /// Questionnaire-wide SDC variables, in declaration order.
        public let variables: [ExpressionVariable]
        /// The contexts the questionnaire is intended for (FHIR `useContext`).
        public let useContexts: [UsageContext]

        public init(
            id: String,
            url: URL?,
            version: String? = nil,
            language: String? = nil,
            title: LocalizedText,
            explainer: LocalizedText,
            purpose: LocalizedText? = nil,
            lifecycle: PublicationLifecycle = .active,
            publisher: String? = nil,
            copyright: String? = nil,
            administrationWarnings: [String] = [],
            entryMode: EntryMode = .random,
            variables: [ExpressionVariable] = [],
            useContexts: [UsageContext] = []
        ) {
            self.id = id
            self.url = url
            self.version = version
            self.language = language
            self.title = title
            self.explainer = explainer
            self.purpose = purpose
            self.lifecycle = lifecycle
            self.publisher = publisher
            self.copyright = copyright
            self.administrationWarnings = administrationWarnings
            self.entryMode = entryMode
            self.variables = variables
            self.useContexts = useContexts
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire {
    /// A group of tasks.
    public struct Section: Hashable, Identifiable, Sendable {
        public var id: String
        public var title: LocalizedText
        /// An abbreviated title for constrained displays (SDC `shortText`).
        public var shortTitle: LocalizedText?
        public var tasks: [Task] {
            didSet {
                Self.passHiddenStateDown(to: &tasks, isSectionHidden: isHidden)
            }
        }
        /// The codes identifying the section's FHIR group (`item.code`).
        public var codes: [Task.Code]
        /// How the section's FHIR group takes part in SDC observation extraction.
        public var observationExtraction: ObservationExtraction?
        /// The linkId of the top-level FHIR group this section was created from, if any.
        ///
        /// `nil` for sections synthesized around ungrouped top-level FHIR items, and for
        /// sections created without one. A hidden section and a section with a condition always have one, because their
        /// group carries the mark or the condition. When set, a generated `QuestionnaireResponse`
        /// wraps this section's answers in an item with this linkId, mirroring the
        /// questionnaire's structure.
        public var fhirGroupId: String? {
            didSet {
                if fhirGroupId == nil, isHidden || enabledCondition != Condition.none {
                    fhirGroupId = id
                }
            }
        }
        /// Whether the section, and with it every task inside it, is hidden from the user (FHIR `questionnaire-hidden`).
        public let isHidden: Bool
        /// Controls when the section, and with it every task inside it, is enabled.
        public let enabledCondition: Condition

        /// Creates a `Section`.
        ///
        /// - parameter id: The section's identifier. Must be unique among all sections within a ``Questionnaire``.
        /// - parameter title: The section's display title.
        /// - parameter shortTitle: An abbreviated title for constrained displays (SDC `shortText`).
        /// - parameter enabledCondition: A ``Questionnaire/Condition`` determining whether the section, and with it every task
        ///     inside it, is enabled. If the section's `enabledCondition` evaluates to `true`, but all of the section's task
        ///     ``Questionnaire/Task/enabledCondition``s evaluate to `false`, the section will be skipped entirely. A section with
        ///     a condition is a FHIR group, which states it, and takes `id` as its linkId without a `fhirGroupId`.
        /// - parameter tasks: The section's ``Questionnaire/Task``s. A section that is a FHIR group holds at least one.
        ///     Note that if a section does not contain any tasks, it may be skipped unconditionally by the `QuestionnaireSheet`.
        /// - parameter codes: The codes identifying the section's FHIR group.
        /// - parameter observationExtraction: How the section's FHIR group takes part in SDC observation extraction.
        /// - parameter fhirGroupId: The linkId of the FHIR group this section mirrors, if any.
        /// - parameter isHidden: Whether the section is hidden from the user, with every task inside it. A hidden section is a FHIR
        ///     group, which carries the mark, and takes `id` as its linkId without a `fhirGroupId`.
        public init(
            id: String,
            title: LocalizedText = "",
            shortTitle: LocalizedText? = nil,
            enabledCondition: Condition = .none,
            tasks: [Task],
            codes: [Task.Code] = [],
            observationExtraction: ObservationExtraction? = nil,
            fhirGroupId: String? = nil,
            isHidden: Bool = false
        ) {
            self.id = id
            self.title = title
            self.shortTitle = shortTitle
            self.codes = codes
            self.observationExtraction = observationExtraction
            self.fhirGroupId = fhirGroupId ?? (isHidden || enabledCondition != Condition.none ? id : nil)
            self.isHidden = isHidden
            self.enabledCondition = enabledCondition
            self.tasks = tasks
            Self.passHiddenStateDown(to: &self.tasks, isSectionHidden: isHidden)
        }

        /// Tells every task whether the section hides it or a question it is nested beneath does.
        private static func passHiddenStateDown(to tasks: inout [Task], isSectionHidden: Bool) {
            var hidden: Set<Task.ID> = []
            var foundCount = -1
            // A nested task usually follows its question, so the second pass finds nothing new and ends this.
            while foundCount != hidden.count {
                foundCount = hidden.count
                for index in tasks.indices {
                    let isWithin = isSectionHidden || tasks[index].parentTaskId.map { hidden.contains($0) } == true
                    if tasks[index].isWithinHiddenItem != isWithin {
                        tasks[index].isWithinHiddenItem = isWithin
                    }
                    if tasks[index].isHidden {
                        hidden.insert(tasks[index].id)
                    }
                }
            }
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Section {
    package func nextEnabledTask(after task: Questionnaire.Task, using responses: QuestionnaireResponses) -> Questionnaire.Task? {
        guard let taskIdx = tasks.firstIndex(of: task) else {
            return nil
        }
        return tasks[taskIdx...].dropFirst().first { !$0.isHidden && responses.shouldEnable(task: $0) }
    }
}
