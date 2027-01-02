//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveQuestionnaire
import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireItemAnswerOption.ValueX {
    /// The id of the option imported from this value, in ASCII: `system|code` for a coding, so that identical codes from
    /// different systems stay distinct, the code alone for a coding without a system, and the type and value for another
    /// value, each text written as ``GroveQuestionnaire/Questionnaire/Task/Kind/ChoiceConfig/Option/token(_:)`` writes it.
    /// `nil` for a value without one.
    var importedOptionId: String? {
        typealias Option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option
        switch self {
        case .coding(let coding):
            guard let code = coding.code?.value?.string else {
                return nil
            }
            guard let system = coding.system?.value?.url else {
                return Option.token(code)
            }
            return "\(system.absoluteString)|\(Option.token(code))"
        case .string(let value):
            return (value.value?.string).map { "string|\(Option.token($0))" }
        case .integer(let value):
            return (value.value?.integer).map { "integer|\($0)" }
        case .date(let value):
            return value.value.map { "date|\($0.description)" }
        case .time(let value):
            return value.value.map { "time|\($0.description)" }
        case .reference:
            return nil
        }
    }

    /// Whether `other`, with the same ``importedOptionId``, is the same answer as written: the import reads both as one
    /// answer. The id holds the type and the value of every value but a coding, whose id does not show whether it has a
    /// system: `urn:s|red` is also the code of a coding without one.
    func isSameWrittenAnswer(as other: Self) -> Bool {
        switch (self, other) {
        case let (.coding(coding), .coding(otherCoding)):
            return coding.system?.value?.url.absoluteString == otherCoding.system?.value?.url.absoluteString
        case (.string, .string), (.integer, .integer), (.date, .date), (.time, .time):
            return true
        default:
            return false
        }
    }
}
