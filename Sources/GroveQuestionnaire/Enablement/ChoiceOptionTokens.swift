//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// How the selected tokens of a choice name its options, compiled once: a token is the id of an option, or else the code of
/// exactly one option, counting an option whose id is that code, also a code with `|` in it. A code that more than one
/// option has names none of them for certain. Ids and codes compare by their exact characters. The form, the exported
/// response and the expression engine read a selection through this one resolution.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct ChoiceOptionTokens: Sendable {
    /// The options a token names.
    package enum Match: Equatable, Sendable {
        /// The option at the position.
        case option(Int)
        /// The options at the positions, which all have the token as their code.
        case ambiguous([Int])
        /// No option.
        case none
    }

    /// The position of the first option with each id.
    private let ids: [ExactText: Int]
    /// The positions of the options with each code, or with it as their id. An option whose id an earlier option has is
    /// left out: validation accepts such an option only as the same answer listed again, which the first one stands for.
    private let codes: [ExactText: [Int]]

    package init(_ options: [Questionnaire.Task.Kind.ChoiceConfig.Option]) {
        var ids: [ExactText: Int] = [:]
        var codes: [ExactText: [Int]] = [:]
        for (position, option) in options.enumerated() {
            let id = ExactText(option.id)
            guard ids[id] == nil else {
                continue
            }
            ids[id] = position
            codes[id, default: []].append(position)
            if let code = option.fhirCoding.map({ ExactText($0.code) }), code != id {
                codes[code, default: []].append(position)
            }
        }
        self.ids = ids
        self.codes = codes
    }

    /// The tokens of a choice's options and the positions of those that `value` selects.
    package static func selection(
        of value: QuestionnaireResponses.Response.Value,
        options: [Questionnaire.Task.Kind.ChoiceConfig.Option]
    ) -> (tokens: ChoiceOptionTokens, selected: Set<Int>) {
        let tokens = ChoiceOptionTokens(options)
        return (tokens, tokens.positions(selectedBy: value.choiceValue.selectedOptions))
    }

    /// The position of the first option with the id.
    package func position(ofId id: Questionnaire.Task.Kind.ChoiceConfig.Option.ID) -> Int? {
        ids[ExactText(id)]
    }

    /// The positions of the options with the code, or with it as their id.
    package func positions(ofCode code: String) -> [Int] {
        codes[ExactText(code)] ?? []
    }

    /// The options that `token` names.
    package func match(_ token: String) -> Match {
        if let position = ids[ExactText(token)] {
            return .option(position)
        }
        guard let candidates = codes[ExactText(token)] else {
            return .none
        }
        return candidates.count == 1 ? .option(candidates[0]) : .ambiguous(candidates)
    }

    /// The positions of the options that `tokens` name each for certain.
    package func positions(selectedBy tokens: some Sequence<String>) -> Set<Int> {
        Set(tokens.lazy.compactMap { token in
            if case .option(let position) = match(token) { position } else { nil }
        })
    }

    /// Whether the follow-up answers stored under `key` belong to an option at one of `selected`: containers are stored
    /// under the option's id, as the form, the export and a resumed draft address them, whichever token selects it.
    package func isSelected(_ key: String, among selected: Set<Int>) -> Bool {
        position(ofId: key).map(selected.contains) ?? false
    }
}
