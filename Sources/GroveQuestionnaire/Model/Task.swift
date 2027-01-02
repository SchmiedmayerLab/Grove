//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
private import GroveFoundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire {
    /// A unit of work the participant is asked to perform as part of the questionnaire (typically a question being asked)
    public struct Task: Hashable, Identifiable, Sendable {
        /// A group of tasks nested inside a ``Questionnaire/Section`` (FHIR item type `group`).
        ///
        /// Groups structure a page without splitting it: they carry a title and a condition
        /// gating every task inside them, and the tasks themselves stay a flat list on the section.
        public struct Group: Hashable, Identifiable, Sendable {
            /// The group's identifier (FHIR `linkId`).
            public var id: String
            /// The group's user-displayed title (FHIR `item.text`).
            public var title: Questionnaire.LocalizedText
            /// An abbreviated title for constrained displays (SDC `shortText`).
            public var shortTitle: Questionnaire.LocalizedText?
            /// Controls when the group, and with it every task inside it, is enabled.
            public var condition: Condition
            /// The codes identifying the group (FHIR `item.code`), such as a panel's LOINC code.
            public var codes: [Code]
            /// How the group takes part in SDC observation extraction.
            public var observationExtraction: Questionnaire.ObservationExtraction?
            /// Whether the group, and with it every task inside it, is hidden from the user (FHIR `questionnaire-hidden`).
            public var isHidden: Bool

            /// Creates a group.
            public init(
                id: String,
                title: Questionnaire.LocalizedText = "",
                shortTitle: Questionnaire.LocalizedText? = nil,
                condition: Condition = .none,
                codes: [Code] = [],
                observationExtraction: Questionnaire.ObservationExtraction? = nil,
                isHidden: Bool = false
            ) {
                self.id = id
                self.title = title
                self.shortTitle = shortTitle
                self.condition = condition
                self.codes = codes
                self.observationExtraction = observationExtraction
                self.isHidden = isHidden
            }
        }

        /// A code identifying a question (FHIR `item.code`).
        public struct Code: Hashable, Sendable {
            public let system: URL?
            public let code: String
            public let display: Questionnaire.LocalizedText?

            public init(system: URL? = nil, code: String, display: Questionnaire.LocalizedText? = nil) {
                self.system = system
                self.code = code
                self.display = display
            }
        }

        /// Media rendered alongside a task or answer option (SDC `itemMedia`).
        public struct Media: Hashable, Sendable {
            /// The media's raw content (typically an image).
            public let data: Data
            /// The media's MIME content type.
            public let contentType: String
            /// The accessibility description (from the attachment's `title`).
            public let altText: Questionnaire.LocalizedText?

            public init(data: Data, contentType: String, altText: Questionnaire.LocalizedText? = nil) {
                self.data = data
                self.contentType = contentType
                self.altText = altText
            }
        }

        /// The task's unique identifier.
        ///
        /// - Important: Task identifiers must be unique across all tasks in all sections of the questionnaire.
        public var id: String
        /// The task's user-displayed title.
        public var title: Questionnaire.LocalizedText
        /// The item's text formatted as Markdown (FHIR `rendering-markdown`), which renderers show in place of the plain
        /// ``title``, or of an instructional task's text.
        public var markdownText: Questionnaire.LocalizedText?
        /// A short display prefix such as question numbering (FHIR `item.prefix`, e.g. "1a.").
        public var prefix: Questionnaire.LocalizedText?
        /// An abbreviated title for constrained displays (SDC `shortText`).
        public var shortTitle: Questionnaire.LocalizedText?
        /// The task's user-displayed subtitle.
        ///
        /// Set this property to an empty string in order to omit the subtitle.
        public var subtitle: Questionnaire.LocalizedText
        /// A footer text displayed below the task.
        public var footer: Questionnaire.LocalizedText
        /// An image rendered alongside the task (SDC `itemMedia`).
        public var media: Media?
        /// The task's kind
        public var kind: Kind
        /// Whether the user is allowed to skip this task.
        public var isOptional: Bool
        /// Controls when the task is enabled.
        ///
        /// Use ``Questionnaire/Condition/none`` to specify that the task does not have a condition and should always be enabled.
        ///
        /// A task's `enabledCondition` can reference any other task in the questionnaire, including tasks
        /// that appear after this one. A task whose conditions reference the task itself, directly or through the conditions of
        /// other tasks, is in a dependency cycle, and its enablement is unknown whatever its other conditions state.
        /// A referenced task that occurs several times, such as a follow-up question beneath each selected option, is read at its
        /// nearest occurrence: among the tasks this one is nested beneath, then the last one before it, then the first one after it.
        public var enabledCondition: Condition
        /// Whether the task's response is read-only (FHIR `item.readOnly`).
        public var isReadOnly: Bool
        /// Whether the task is hidden from the user (FHIR `questionnaire-hidden`).
        ///
        /// Hidden tasks are not rendered, need no answer for the questionnaire to complete, and exist to carry
        /// pre-populated or calculated values; their responses are still exported. Whether a hidden task is enabled must
        /// still be decidable for the questionnaire to complete, as for any other task.
        /// A task inside a hidden group or section, or nested beneath a hidden question, is hidden as well, whatever is
        /// set here.
        public var isHidden: Bool {
            get { isMarkedHidden || isWithinHiddenItem || groupPath.contains(where: \.isHidden) }
            set { isMarkedHidden = newValue }
        }
        /// Whether the task itself is marked as hidden, which is what an export states on its item.
        package private(set) var isMarkedHidden: Bool
        /// Whether the task belongs to a hidden section or is nested beneath a hidden question. Its section sets it.
        var isWithinHiddenItem = false
        /// The task's pre-populated starting value (FHIR `item.initial` /
        /// `answerOption.initialSelected`), still editable by the user.
        public var initialValue: QuestionnaireResponses.Response.Value?
        /// The SDC `initialExpression` that supplies the initial value, when imported
        /// from FHIR. It remains distinct from ``initialValue`` so export is lossless.
        public var initialExpression: String?
        /// An expression continuously recomputing this task's value from other answers
        /// (SDC `calculatedExpression`), evaluated by the questionnaire's expression engine.
        public var calculatedExpression: String?
        /// Item-scoped SDC variables, in declaration order.
        public var variables: [Questionnaire.ExpressionVariable]
        /// Authored cross-field validation rules (FHIR `targetConstraint`).
        public var constraints: [Constraint]
        /// The codes identifying the question itself (FHIR `item.code`), carried unchanged.
        ///
        /// Standardised instruments identify their items this way — the LOINC code of a
        /// PHQ-9 question, say — so the codes survive import and export untouched.
        public var codes: [Code]
        /// The element definition this item is derived from (FHIR `item.definition`).
        public var definition: URL?
        /// How the task takes part in SDC observation extraction.
        public var observationExtraction: Questionnaire.ObservationExtraction?
        /// The (non-page-level) groups enclosing this task, outermost first.
        ///
        /// Empty for ungrouped tasks. The task is only enabled while every enclosing group's
        /// ``Group/condition`` holds, and both the exported questionnaire and a generated
        /// `QuestionnaireResponse` restore the hierarchy from this path.
        public var groupPath: [Group]
        /// The id of the question task this task was nested under in the source FHIR questionnaire.
        ///
        /// `nil` for natively authored and non-nested tasks. Set by the FHIR conversion so a
        /// generated `QuestionnaireResponse` can nest this task's answers beneath its parent.
        public var parentTaskId: Task.ID?

        /// Creates a new task.
        public init(
            id: String,
            title: Questionnaire.LocalizedText,
            markdownText: Questionnaire.LocalizedText? = nil,
            prefix: Questionnaire.LocalizedText? = nil,
            shortTitle: Questionnaire.LocalizedText? = nil,
            subtitle: Questionnaire.LocalizedText = "",
            footer: Questionnaire.LocalizedText = "",
            media: Media? = nil,
            kind: Kind,
            isOptional: Bool = false,
            enabledCondition: Condition = .none,
            isReadOnly: Bool = false,
            isHidden: Bool = false,
            initialValue: QuestionnaireResponses.Response.Value? = nil,
            initialExpression: String? = nil,
            calculatedExpression: String? = nil,
            variables: [Questionnaire.ExpressionVariable] = [],
            constraints: [Constraint] = [],
            codes: [Code] = [],
            definition: URL? = nil,
            observationExtraction: Questionnaire.ObservationExtraction? = nil,
            groupPath: [Group] = [],
            parentTaskId: Task.ID? = nil
        ) {
            self.id = id
            self.title = title
            self.markdownText = markdownText
            self.prefix = prefix
            self.shortTitle = shortTitle
            self.subtitle = subtitle
            self.footer = footer
            self.media = media
            self.kind = kind
            self.isOptional = isOptional
            self.enabledCondition = enabledCondition
            self.isReadOnly = isReadOnly
            self.isMarkedHidden = isHidden
            self.initialValue = initialValue
            self.initialExpression = initialExpression
            self.calculatedExpression = calculatedExpression
            self.variables = variables
            self.constraints = constraints
            self.codes = codes
            self.definition = definition
            self.observationExtraction = observationExtraction
            self.groupPath = groupPath
            self.parentTaskId = parentTaskId
        }
    }
}
