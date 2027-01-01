//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation


/// A single-select choice question whose options are only known at runtime.
///
/// Reach for this when the options cannot be spelled out in Swift — an `answerValueSet`
/// resolved from a server, or a list assembled from data. The answer is the selected
/// option's code, so nothing checks it; prefer ``ChoiceQuestion`` whenever the options
/// are known at compile time.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct DynamicChoiceQuestion: TypedQuestion {
    public typealias Answer = String

    public var _core = ComponentCore() // swiftlint:disable:this identifier_name
    public let id: Questionnaire.Task.ID
    let title: String
    let choices: [Choice]
    var system: URL?
    var allowsMultipleSelection = false
    var hasOtherOption = false
    var otherOptionLabel: String?
    var presentation = Questionnaire.Task.Kind.ChoiceConfig.Presentation.list
    var orientation = Questionnaire.Task.Kind.ChoiceConfig.Orientation.vertical
    var followUps: [Questionnaire.Task] = []

    /// The options of the declared choices.
    var options: [Questionnaire.Task.Kind.ChoiceConfig.Option] {
        choices.map { $0.option(defaultSystem: system) }
    }

    /// Creates a single-select choice question.
    /// - parameter id: The question's linkId.
    /// - parameter title: The question text.
    /// - parameter system: The default coding system of the options.
    /// - parameter choices: The answer options.
    public init(_ id: Questionnaire.Task.ID, _ title: String, system: URL? = nil, choices: [Choice]) {
        self.id = id
        self.title = title
        self.system = system
        self.choices = choices
    }

    public func _extractAnswer(from value: QuestionnaireResponses.Response.Value) -> String? { // swiftlint:disable:this identifier_name
        let tokens = ChoiceOptionTokens(options)
        return value.choiceValue.selectedOptions.first.flatMap { code(of: $0, in: tokens) }
    }

    /// The code of the declared choice that `token` selects, as the form resolves it with `tokens`, those of ``options``:
    /// by its option's id, else by a code no other choice has; `nil` for a token that selects none, or several.
    func code(of token: String, in tokens: ChoiceOptionTokens) -> String? {
        guard case .option(let position) = tokens.match(token) else {
            return nil
        }
        return choices[position].code
    }

    /// Adds a free-text "Other" option (FHIR item type `open-choice`).
    public func allowsOther(_ label: String? = nil) -> Self {
        var copy = self
        copy.hasOtherOption = true
        copy.otherOptionLabel = label
        return copy
    }

    /// Renders the options as a compact menu (`drop-down` itemControl).
    public func dropDown() -> Self {
        var copy = self
        copy.presentation = .dropDown
        return copy
    }

    /// Renders a type-ahead filter over the options (`autocomplete` itemControl).
    public func autocomplete() -> Self {
        var copy = self
        copy.presentation = .autocomplete
        return copy
    }

    /// Lays the options out horizontally (`questionnaire-choiceOrientation`).
    public func horizontal() -> Self {
        var copy = self
        copy.orientation = .horizontal
        return copy
    }

    /// Questions asked once per selected option, presented on a pushed page.
    ///
    /// The follow-ups export as items nested beneath the question, and their answers as
    /// `answer.item` — FHIR's own "asked in the context of this answer".
    public func followUp(@SectionContentBuilder content: () -> [any QuestionnaireComponent]) -> Self {
        var copy = self
        copy.followUps += content().flatMap { $0._makeTasks() }
        return copy
    }

    public func _storeAnswer(_ answer: String) -> QuestionnaireResponses.Response.Value { // swiftlint:disable:this identifier_name
        let options = self.options
        return .choice(.init(selectedOptions: [optionId(for: answer, among: options, tokens: ChoiceOptionTokens(options))]))
    }

    /// The stored option id for an answer, resolved as the form resolves a token with `tokens`, those of `options`: an
    /// option's id as it is, else the id of the one option with exactly that code. A code that several options have, such
    /// as in two systems, names none of them and is kept as it is, so the form leaves its enablement unknown and the
    /// export refuses it.
    func optionId(
        for code: String,
        among options: [Questionnaire.Task.Kind.ChoiceConfig.Option],
        tokens: ChoiceOptionTokens
    ) -> Questionnaire.Task.Kind.ChoiceConfig.Option.ID {
        guard case .option(let position) = tokens.match(code) else {
            return code
        }
        return options[position].id
    }

    func makeConfig() -> Questionnaire.Task.Kind.ChoiceConfig {
        .init(
            options: options,
            hasFreeTextOtherOption: hasOtherOption,
            freeTextOtherOptionLabel: otherOptionLabel.map { .init($0) },
            allowsMultipleSelection: allowsMultipleSelection,
            presentation: presentation,
            orientation: orientation,
            followUpTasks: followUps
        )
    }

    public func _makeTasks() -> [Questionnaire.Task] { // swiftlint:disable:this identifier_name
        var task = Questionnaire.Task(id: id, title: .init(title), kind: .choice(makeConfig()))
        _core.apply(to: &task)
        return [task]
    }

    /// A condition that holds while the option with the given code is selected.
    public func selected(_ code: String) -> Questionnaire.Condition {
        let options = self.options
        let token = optionId(for: code, among: options, tokens: ChoiceOptionTokens(options))
        return .responseValueComparison(taskId: id, operator: .equal, value: .SCMCOption(id: token))
    }
}
