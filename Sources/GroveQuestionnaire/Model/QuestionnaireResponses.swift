//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
private import GroveFoundation
public import Observation


/// Stores and manages responses to a questionnaire.
///
/// ## Topics
///
/// ### Instance Properties
/// - ``id``
/// - ``questionnaire``
/// - ``responses``
///
/// ### Path Utilities
/// - ``ResponsesPath``
/// - ``ResponsePath``
/// - ``ResponsePathComponent``
///
/// ### Custom Response Support
/// - ``CustomResponseValueProtocol``
///
/// ### Response Data Types
/// - ``Response``
/// - ``ChoiceResponse``
/// - ``ImageAnnotation``
/// - ``CollectedAttachment``
@available(iOS 18, macOS 15, watchOS 11, *)
@Observable
public final class QuestionnaireResponses: Identifiable {
    /// The responses object's variant.
    ///
    /// There are two kinds of ``QuestionnaireResponses`` instances:
    /// 1. Root-level:
    ///     Owns a ``Responses`` object, which contains all responses collected for a questionnaire.
    /// 2. Nested/Inner-level:
    ///     Provides a scoped view into another ``QuestionnaireResponses`` instance.
    ///     In this case, the variant carries, in addition to the parent instance, a ``ResponsesPath`` connecting the current instance to its parent.
    ///     This is used when dealing with nested questions.
    ///     For example, a ``QuestionnaireResponses`` in
    ///
    /// This approach (of having the root/nested variant) is used to provide a common interface for accessing task responses,
    /// regardless of whether they are top-level tasks, or nested within some other response.
    /// In both cases, we can simply inject a ``QuestionnaireResponses`` instance into the SwiftUI view hierarchy,
    /// and the ``QuestionnaireSectionView`` will be able to work with it.
    ///
    /// Additionally, this approach allows us to have the type work correctly with the `Observation` framework, which is required for SwiftUI to properly trigger view updates.
    enum Variant {
        /// The root ``QuestionnaireResponses`` instance, which stores all responses.
        case root(Responses)
        /// A view into another ``QuestionnaireResponses`` instances, scoped to see only the responses at a specific path.
        case view(parent: QuestionnaireResponses, pathFromParent: ResponsesPath)
    }

    /// Identifies one state of one root's answers, independently of its persisted response ID.
    /// A restored draft gets a fresh identity even when it keeps the same ``id``.
    package struct Revision: Equatable, Sendable {
        // periphery:ignore - read by synthesized Equatable to distinguish response roots
        private let rootInstanceId = UUID()
        fileprivate var number = 0

        /// Whether this revision is the one that directly follows `other` of the same root.
        package func isSuccessor(of other: Self) -> Bool {
            rootInstanceId == other.rootInstanceId && number == other.number + 1
        }
    }

    /// An id identifying this responses instance
    public let id: UUID
    
    /// The questionnaire from which these responses were collected.
    public let questionnaire: Questionnaire
    
    private(set) var _variant: Variant { // swiftlint:disable:this identifier_name
        didSet {
            switch (oldValue, _variant) {
            case (.root, .root), (.view, .view):
                // ok
                break
            case (.root, .view), (.view, .root):
                preconditionFailure("Detected invalid variant kind change in \(Self.self)")
            }
            switch _variant {
            case .root(let responses):
                let sanitized = responses.sanitized()
                if sanitized.isChanged {
                    _variant = .root(sanitized.responses)
                }
                _revision.number += 1
                recalculateExpressions()
            case .view:
                break
            }
        }
    }


    /// Guards ``recalculateExpressions()`` against re-entrancy: storing a calculated
    /// value mutates the responses, which triggers the observer again.
    private var isRecalculating = false
    /// How many recalculations stopped because an expression changed the answers while they were evaluated; the values
    /// they computed were not stored.
    @ObservationIgnored package private(set) var interruptedRecalculations = 0

    /// The authored expressions that failed while these responses were collected.
    ///
    /// An expression that throws is a defect in the instrument, not something the
    /// participant did: the evaluator refuses to guess, so the failure is kept here (and
    /// logged) instead of being read as "the condition did not hold". Each expression is
    /// recorded once. Not observed — conditions are evaluated while views render.
    public var expressionFailures: [ExpressionFailure] {
        root.describeExpressionFailures()
        return root.describedFailures
    }
    @ObservationIgnored private var describedFailures: [ExpressionFailure] = []
    /// The failures recorded but not yet described: an error's description can be of any size, so it is made after the
    /// evaluation that met the failure, outside its steps.
    @ObservationIgnored private var undescribedFailures: [(failure: ExpressionFailure, error: any Error)] = []
    /// The item and the exact text of the expression of each of ``expressionFailures``, so that recording one again is a
    /// lookup; canonically equivalent expressions can differ.
    @ObservationIgnored private var recordedFailures: Set<[ExactText?]> = []
    
    var pathFromRoot: ResponsesPath {
        switch _variant {
        case .root:
            ResponsesPath()
        case let .view(parent, pathFromParent):
            parent.pathFromRoot.appending(pathFromParent)
        }
    }
    
    /// The responses collected from the questionnaire.
    public package(set) var responses: Responses {
        get {
            switch _variant {
            case .root(let responses):
                responses
            case let .view(parent, pathFromParent):
                parent.responses[pathFromParent]
            }
        }
        set {
            switch _variant {
            case .root:
                _variant = .root(newValue)
            case let .view(parent, pathFromParent):
                parent.responses[pathFromParent] = newValue
            }
        }
    }
    
    /// The root's current revision; not observed, it is read while views render.
    @ObservationIgnored private var _revision = Revision()

    /// What enableWhen evaluation derives from the questionnaire and the answers; not observed, it is filled while
    /// views render. Kept on the root.
    @ObservationIgnored var enablementCache = EnablementCache()

    /// Which state the answers are in: the same as long as nothing changed, whichever view they are read through.
    ///
    /// Anything derived from the answers, like an expression engine's encoding of them, can be kept for as long
    /// as the revision stays.
    package var revision: Revision {
        switch _variant {
        case .root:
            _revision
        case let .view(parent, _):
            parent.revision
        }
    }

    /// The complete response tree, including when accessed from a choice's follow-up questions.
    package var root: QuestionnaireResponses {
        switch _variant {
        case .root:
            self
        case .view(let parent, _):
            parent.root
        }
    }


    package init(id: UUID = UUID(), questionnaire: Questionnaire) {
        self.id = id
        self.questionnaire = questionnaire
        _variant = .root(Responses())
        // Found before any evaluation, which a lookup meanwhile is answered with.
        enablementCache.firstTask = questionnaire.sections.lazy.flatMap(\.tasks).first.map { (id: $0.id, title: $0.title) }
        // FHIR initial[x] / initialSelected: seed declared starting values, which the
        // user can still edit (and which satisfy required readOnly items).
        for task in questionnaire.sections.lazy.flatMap(\.tasks) {
            if let initialValue = task.initialValue {
                responses[task.id] = .init(value: initialValue)
            }
        }
    }
    
    private init(parent: QuestionnaireResponses, pathFromParent: ResponsesPath) {
        id = parent.id
        questionnaire = parent.questionnaire
        _variant = .view(parent: parent, pathFromParent: pathFromParent)
    }

    package func view(appending path: ResponsesPath) -> Self {
        Self(parent: self, pathFromParent: path)
    }

    /// Recomputes every task with an SDC `calculatedExpression`, in document order,
    /// so score items stay current as the participant answers.
    private func recalculateExpressions() {
        guard !isRecalculating else {
            return
        }
        let calculatedTasks = questionnaire.sections.lazy.flatMap(\.tasks).filter { $0.calculatedExpression != nil }
        guard calculatedTasks.contains(where: { _ in true }) else {
            return
        }
        guard let engine = questionnaire.expressionEngine else {
            // A questionnaire declared in Swift carries no engine until `withExpressionEngine(clock:)`
            // attaches one. Saying so beats leaving every computed value empty, which reads as
            // a scoring bug rather than a setup step.
            let title = questionnaire.metadata.title.base
            // os.Logger redacts interpolated values unless marked public; swift-log has no such concept.
            #if canImport(os)
            Self.logger.warning("\(title, privacy: .public) has calculated expressions but no expression engine; call withExpressionEngine(clock:) on it.")
            #else
            Self.logger.warning("\(title) has calculated expressions but no expression engine; call withExpressionEngine(clock:) on it.")
            #endif
            return
        }
        isRecalculating = true
        defer {
            isRecalculating = false
        }
        // Every value of a pass is read against the same answers and written in one go: a write invalidates what
        // the engine derived from the answers, and one per calculated item made an answer cost as many encodings.
        // A calculated item that reads another settles in the next pass, a chain of them in as many passes as it
        // is long; what has not settled by then is a cycle and stays as it is.
        // A pass may deselect an option, or empty a value, that a later pass restores, so nested answers come from the
        // answers before the recalculation as well.
        let original = responses
        for _ in calculatedTasks.indices {
            let start = revision
            let (updated, isChanged) = calculatedValues(of: calculatedTasks, keeping: original, with: engine)
            // Values computed while an expression changed the answers describe neither; storing them would also undo the change.
            guard revision == start else {
                interruptedRecalculations += 1
                return
            }
            // A changed value is recorded as it is written, since comparing the trees would follow their depth.
            guard isChanged else {
                return
            }
            responses = updated
        }
    }

    /// The answers with the value of every calculated task computed against the current answers, and whether one changed;
    /// a changed value keeps the nested answers `original` held, of a choice those of its selected options.
    private func calculatedValues(
        of calculatedTasks: some Sequence<Questionnaire.Task>,
        keeping original: Responses,
        with engine: any QuestionnaireExpressionEngine
    ) -> (responses: Responses, isChanged: Bool) {
        var updated = responses
        var isChanged = false
        for task in calculatedTasks {
            guard let expression = task.calculatedExpression else {
                continue
            }
            do {
                guard let value = try engine.evaluateValue(expression, for: task, in: self) else {
                    continue
                }
                if !isWritten(value, as: updated[task.id].value) {
                    // The follow-up answers of a choice option, stored under its id, stay while any token selects it; the
                    // containers of a custom kind name no option and stay, until sanitizing takes those of an empty value.
                    var kept = updated[task.id].nestedResponses
                    kept.merge(original[task.id].nestedResponses) { current, _ in current }
                    if case .choice(let config) = task.kind.variant {
                        let (tokens, selected) = ChoiceOptionTokens.selection(of: value, options: config.options)
                        kept = kept.filter { identifier, _ in
                            switch identifier {
                            case .choiceOption(let optionId): tokens.isSelected(optionId, among: selected)
                            }
                        }
                    }
                    updated[task.id] = .init(value: value, nestedResponses: kept)
                    isChanged = true
                }
            } catch {
                recordExpressionFailure(expression, for: task.id, error: error)
            }
        }
        return (updated, isChanged)
    }
}


// MARK: Expression Diagnostics

@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    /// An authored expression that could not be evaluated against the collected responses.
    public struct ExpressionFailure: Hashable, Sendable {
        /// The item carrying the expression, if it was not questionnaire-level.
        public let taskId: Questionnaire.Task.ID?
        /// The expression as authored.
        public let expression: String
        /// What went wrong.
        public let reason: String
    }

    private static let logger = Logger(subsystem: "org.grovealliance.questionnaire", category: "Expressions")

    func recordExpressionFailure(_ expression: String, for taskId: Questionnaire.Task.ID?, error: some Error) {
        switch _variant {
        case .root:
            guard recordedFailures.insert([taskId.map(ExactText.init), ExactText(expression)]).inserted else {
                return
            }
            undescribedFailures.append((.init(taskId: taskId, expression: expression, reason: ""), error))
        case .view(let parent, pathFromParent: _):
            parent.recordExpressionFailure(expression, for: taskId, error: error)
        }
    }

    /// Describes and logs the failures recorded since the last description.
    func describeExpressionFailures() {
        let root = root
        let failures = root.undescribedFailures
        root.undescribedFailures = []
        for (failure, error) in failures {
            let (taskId, expression) = (failure.taskId, failure.expression)
            let reason = String(describing: error)
            root.describedFailures.append(.init(taskId: taskId, expression: expression, reason: reason))
            let owner = taskId ?? questionnaire.id
            #if canImport(os)
            Self.logger.error("Expression on '\(owner, privacy: .public)' failed: \(expression, privacy: .public) — \(reason, privacy: .public)")
            #else
            Self.logger.error("Expression on '\(owner)' failed: \(expression) — \(reason)")
            #endif
        }
    }
}


// MARK: Completeness

@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    package func hasResponse(for task: Questionnaire.Task) -> Bool {
        switch task.kind.variant {
        case .instructional:
            // instructional tasks never collect a response; they are always considered as being complete.
            true
        case .boolean, .choice, .freeText, .dateTime, .numeric, .fileAttachment, .custom:
            responses[task.id].value != .none
        }
    }
    
    
    package func isMissingResponse(for task: Questionnaire.Task) -> Bool {
        // NOTE: on platforms without UIKit (eg macOS, which isn't officially supported yet), a required annotate-image
        // task can never satisfy this check; see the non-UIKit branch of `AnnotateImageQuestionKind.makeView(for:using:response:)` for more info.
        // A hidden task is never shown, so its missing answer never blocks completion.
        !task.isOptional && !task.isHidden && shouldEnable(task: task) && !hasResponse(for: task)
    }
    
    func isMissingResponses(in section: Questionnaire.Section) -> Bool {
        section.tasks.contains { task in
            isMissingResponse(for: task)
        }
    }
    
    /// Determines whether the questionnaire is currently complete in the specified section.
    ///
    /// This function returns `true` iff all currently enabled required tasks have responses, and none of these responses are invalid.
    package func isComplete(in section: Questionnaire.Section) -> Bool {
        !isMissingResponses(in: section) && section.tasks.allSatisfy { task in
            // either the task is hidden or disabled, or its response is valid.
            task.isHidden || !shouldEnable(task: task) || validateResponse(for: task).isOk
        }
    }

    /// Returns the first task in the section that currently prevents the section from being complete.
    ///
    /// For example, if a required task is missing a response or its response is invalid, it would get returned.
    func firstTaskPreventingCompletion(of section: Questionnaire.Section) -> Questionnaire.Task? {
        section.tasks.first { task in
            !task.isHidden && (isMissingResponse(for: task) || !validateResponse(for: task).isOk)
        }
    }
    
    /// Determines the next section, taking into account the current responses and task conditions.
    ///
    /// This function automatically skips empty sections, if e.g. a section doesn't contain any tasks, or all of the section's tasks should be skipped, because of their conditions.
    package func nextSection(
        after section: Questionnaire.Section,
        in sections: some Collection<Questionnaire.Section>
    ) -> Questionnaire.Section? {
        guard let sectionIdx = sections.firstIndex(of: section) else {
            return nil
        }
        let remainingSections = sections[sectionIdx...].dropFirst()
        return remainingSections.first { section in
            section.tasks.contains { shouldEnable(task: $0) }
        }
    }
}


/// Whether `value` is `stored` with its texts written in the same characters: a value in another Unicode normalization
/// is equal to it, but a condition and the export read it as another value.
@available(iOS 18, macOS 15, watchOS 11, *)
private func isWritten(_ value: QuestionnaireResponses.Response.Value, as stored: QuestionnaireResponses.Response.Value) -> Bool {
    guard value == stored else {
        return false
    }
    switch (value, stored) {
    case let (.string(lhs), .string(rhs)), let (.quantity(_, lhs), .quantity(_, rhs)):
        return lhs.utf8.elementsEqual(rhs.utf8)
    case let (.choice(lhs), .choice(rhs)):
        return Set(lhs.selectedOptions.map(ExactText.init)) == Set(rhs.selectedOptions.map(ExactText.init))
            && (lhs.freeTextOtherResponse ?? "").utf8.elementsEqual((rhs.freeTextOtherResponse ?? "").utf8)
    default:
        return true
    }
}
