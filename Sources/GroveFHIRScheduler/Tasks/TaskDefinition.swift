//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import ModelsR4


/// A task as an app defines it, before it is registered.
///
/// ```swift
/// let bloodPressure = TaskDefinition(
///     id: "bp-weekly",
///     title: TaskDefinition.Text(localized: "Measure your blood pressure"),
///     schedule: .weekly(every: 2, on: .monday, at: "09:00"),
///     reminder: .atStart
/// )
/// ```
///
/// Everything in a definition has to be the same on all devices that register the same revision of a task set, also across platforms.
/// It must not depend on the device's language, time zone or the current date. Texts from a string catalog can be different, see
/// ``TaskDefinition/Text/init(localized:)``.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct TaskDefinition: Identifiable, Hashable, Sendable {
    /// Identifies the task among the tasks of the app. It must never change.
    ///
    /// It can only contain ASCII characters without spaces.
    public var id: String
    /// The title.
    public var title: Text
    /// The instructions.
    public var instructions: Text?
    /// The kind of task.
    public var category: Category?
    /// When the task is due.
    public var schedule: TaskSchedule
    /// When the user may complete an occurrence.
    public var completionPolicy: CompletionPolicy
    /// Whether and when a device reminds the user.
    public var reminder: Reminder?
    /// The canonical URL of the study component that the task comes from, for example `urn:uuid:` with the id of the component.
    public var component: String?
    /// What the app wants to remember about the task, such as what it does when the user starts it.
    ///
    /// Every occurrence has the values of its ``TaskOccurrence/version``. They are a part of the task like its title: other values need a new revision, and a
    /// completed occurrence keeps the ones from when the user completed it. The keys can only contain ASCII characters without spaces.
    public var values: [String: Value]
    /// The first day on which the task applies, if the user already had it before, for example in another scheduler.
    ///
    /// Without one, the task applies from the day on which it is registered for the first time, and nothing before that day is missed. If the ``schedule``
    /// has no start date, it counts from the first day.
    ///
    /// The first day is only used if the task isn't stored yet. A day in the future has no effect, and neither has one before the start date.
    public var firstDay: LocalDate?
    /// Whether another end of the ``schedule`` needs a new revision. It doesn't if the end depends on the user and not on the app, as in a study.
    package var isEndPartOfRevision = true
    /// The day before which the task doesn't apply, if it is known. On a device further west, it can still be the day before.
    ///
    /// It has no effect if the ``firstDay`` is an earlier one.
    package var earliestDay: LocalDate?
    /// Whether the task applies from the ``earliestDay`` on, also if it is registered later.
    ///
    /// This only counts as long as no other revision of the same run has written anything. What another one adds applies from the day on which it is added.
    package var appliesFromEarliestDay = false

    /// Creates a definition.
    ///
    /// - Parameters:
    ///   - id: Identifies the task among the tasks of the app. It must never change, and can only contain ASCII characters without spaces.
    ///   - title: The title. A string literal isn't looked up in a string catalog, unlike in SwiftUI. Use ``TaskDefinition/Text/init(localized:)`` for that.
    ///   - instructions: The instructions.
    ///   - category: The kind of task.
    ///   - schedule: When the task is due.
    ///   - completionPolicy: When the user may complete an occurrence.
    ///   - reminder: Whether and when a device reminds the user.
    ///   - component: The canonical URL of the study component that the task comes from.
    ///   - values: What the app wants to remember about the task.
    ///   - firstDay: The first day on which the task applies, if the user already had it before.
    public init(
        id: String,
        title: Text,
        instructions: Text? = nil,
        category: Category? = nil,
        schedule: TaskSchedule,
        completionPolicy: CompletionPolicy = .sameDay,
        reminder: Reminder? = nil,
        component: String? = nil,
        values: [String: Value] = [:],
        firstDay: LocalDate? = nil
    ) {
        self.id = id
        self.title = title
        self.instructions = instructions
        self.category = category
        self.schedule = schedule
        self.completionPolicy = completionPolicy
        self.reminder = reminder
        self.component = component
        self.values = values
        self.firstDay = firstDay
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition {
    /// Checks whether the scheduler can store this task.
    package func validate() throws(FHIRScheduler.InvalidTaskSet) {
        let problem: String? = if !TaskIdentifier.isValid(id) {
            "The id may only contain ASCII characters without spaces."
        } else if let problem = title.problem ?? instructions?.problem {
            problem
        } else if let instructions, instructions.language != title.language {
            """
            The title and the instructions have to be in the same language, but the title is \(title.languageDescription), and the instructions are \
            \(instructions.languageDescription).
            """
        } else if let category, !category.code.isFHIRCode || !category.system.isCanonicalURI {
            "The category needs a code, and a URI without spaces and special characters as its code system."
        } else if let component, component.contains(where: \.isWhitespace) || Canonical(stringLiteral: component).description != component {
            "The component isn't a canonical URL."
        } else if values.keys.contains(where: { !TaskIdentifier.isValid($0) }) {
            "The keys of the values may only contain ASCII characters without spaces."
        } else if let (key, problem) = values.lazy.compactMap({ key, value in value.problem.map { (key, $0) } }).min(by: { $0.0 < $1.0 }) {
            "The value for '\(key)' \(problem)."
        } else if case .after(let triggers) = schedule.start, triggers.contains(where: { $0.task == id && $0.days == 0 }) {
            "A task that follows itself has to be due at least 1 day later."
        } else {
            schedule.problem
        }
        if let problem {
            throw .task(id: id, reason: problem)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskDefinition.Text {
    fileprivate var languageDescription: String {
        language.map { "in '\($0)'" } ?? "a text without a language"
    }

    /// The reason why this text can't be stored, if there is one. FHIR doesn't allow empty strings.
    fileprivate var problem: String? {
        if text.isEmpty || translations.values.contains(where: \.isEmpty) {
            "The title, the instructions or one of their translations is empty."
        } else if let language = ([language].compactMap(\.self) + translations.keys).first(where: { !$0.isLanguageTag }) {
            "'\(language)' isn't a language tag such as 'en' or 'en-US'."
        } else {
            nil
        }
    }
}
