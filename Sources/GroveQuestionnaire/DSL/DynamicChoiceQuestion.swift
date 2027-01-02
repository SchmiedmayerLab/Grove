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
        .choice(.init(selectedOptions: Set(optionIds(for: [answer]))))
    }

    /// The stored option ids for answers, each a code: the id of the first declared choice with exactly that code, when
    /// every choice with it is the same coding, listed again. A code of different codings, such as in two systems, or of
    /// none is kept as it is, so the form reads it as a token that names no option for certain, leaves the enablement of a
    /// condition on it unknown, and the export refuses it; if an option has it as its id, also in another Unicode
    /// normalization, it is kept behind as many NUL characters as it takes to be neither an option's id nor a declared code,
    /// so that it selects no other answer and names no option in other characters. The codes are indexed once.
    func optionIds(for codes: [String]) -> [Questionnaire.Task.Kind.ChoiceConfig.Option.ID] {
        let options = options
        var positions: [ExactText: [Int]] = [:]
        for (position, choice) in choices.enumerated() {
            positions[ExactText(choice.code), default: []].append(position)
        }
        // Canonical, as the questionnaire's check finds the option a condition names.
        let ids = Set(options.map(\.id))
        return codes.map { code in
            if let matching = positions[ExactText(code)], let first = matching.first,
               matching.allSatisfy({ options[$0].fhirCoding == options[first].fhirCoding }) {
                return options[first].id
            }
            guard ids.contains(code) else {
                return code
            }
            // Each NUL makes the token longer than the one before, so the ids and codes it could meet run out.
            var token = "\u{0}\(code)"
            while ids.contains(token) || positions[ExactText(token)] != nil {
                token = "\u{0}\(token)"
            }
            return token
        }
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
        .responseValueComparison(taskId: id, operator: .equal, value: .SCMCOption(id: optionIds(for: [code])[0]))
    }
}
