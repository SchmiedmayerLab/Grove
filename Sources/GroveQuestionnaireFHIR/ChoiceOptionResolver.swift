//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire


/// Resolves a FHIR Coding against the closed options on one questionnaire item.
///
/// A system-qualified Coding is always an exact `(system, code)` match. A Coding that
/// genuinely omits `system` is the option without a system and that code, and otherwise may use
/// code-only matching, but only when that code identifies exactly one option. Picking the first suffix match would make option order change clinical
/// meaning when two code systems reuse the same code.
@available(iOS 18, macOS 15, watchOS 11, *)
enum ChoiceOptionResolver {
    typealias Option = GroveQuestionnaire.Questionnaire.Task.Kind.ChoiceConfig.Option

    enum ResolutionError: LocalizedError, CustomStringConvertible, Equatable {
        case ambiguousCode(code: String, optionIDs: [String])

        /// The message, also where the error is written with `String(describing:)` or interpolated.
        var description: String {
            switch self {
            case let .ambiguousCode(code, optionIDs):
                "Code-only choice '\(code)' is ambiguous across options: \(optionIDs.joined(separator: ", "))."
            }
        }

        var errorDescription: String? {
            description
        }
    }

    /// The options of one item indexed by their codings, built once per option list for every coding resolved against it.
    struct Codings {
        private let options: [Option]
        private let tokens: ChoiceOptionTokens
        /// The position of the first option with each coding, by its system, `nil` for none, and its code.
        private let coded: [URL?: [ExactText: Int]]
        /// The position of the first option without a coding or an answer value with each id.
        private let plain: [ExactText: Int]

        init(_ options: [Option]) {
            var coded: [URL?: [ExactText: Int]] = [:]
            var plain: [ExactText: Int] = [:]
            for (position, option) in options.enumerated() {
                if let coding = option.fhirCoding, coded[coding.system]?[ExactText(coding.code)] == nil {
                    coded[coding.system, default: [:]][ExactText(coding.code)] = position
                }
                if option.fhirCoding == nil, option.answerValue == nil, plain[ExactText(option.id)] == nil {
                    plain[ExactText(option.id)] = position
                }
            }
            self.options = options
            self.tokens = ChoiceOptionTokens(options)
            self.coded = coded
            self.plain = plain
        }

        /// The option a coding selects. With a system, that is the option with the same system and code. Without one, it is
        /// the option whose coding has no system and that code, else the option without a coding with that id, or otherwise
        /// the one option whose coding has that code. An option whose id is `code` while another option has it as its code
        /// makes the code ambiguous.
        func option(system: URL?, code: String) throws -> Option? {
            if system != nil {
                return coded[system]?[ExactText(code)].map { options[$0] }
            }
            if let option = try systemlessOption(code: code) ?? plain[ExactText(code)].map({ options[$0] }) {
                return option
            }
            let candidates = tokens.positions(ofCode: code)
            guard candidates.count <= 1 else {
                throw ResolutionError.ambiguousCode(code: code, optionIDs: candidates.map { options[$0].id }.sorted())
            }
            // A coding states a code; an id that happens to have its characters is no evidence of it.
            guard let position = candidates.first, options[position].fhirCoding?.code.utf8.elementsEqual(code.utf8) == true else {
                return nil
            }
            return options[position]
        }

        /// The option a code string of an expression names: the option whose coding has no system and that code, else the
        /// option without a coding with that id, or otherwise the one option whose coding has that code, whatever its
        /// system. Only codes count here, since an expression states a code and never an option id; two options with
        /// different ids and that code make it ambiguous.
        func option(expressionCode code: String) throws -> Option? {
            if let option = try systemlessOption(code: code) ?? plain[ExactText(code)].map({ options[$0] }) {
                return option
            }
            return try one(of: codedPositions(code: code), code: code)
        }

        /// The one option whose coding has no system and the code; two with different ids make it ambiguous.
        private func systemlessOption(code: String) throws -> Option? {
            try one(of: codedPositions(code: code).filter { options[$0].fhirCoding?.system == nil }, code: code)
        }

        /// The options whose coding has the code, in any system, an id listed again left out.
        private func codedPositions(code: String) -> [Int] {
            tokens.positions(ofCode: code).filter { options[$0].fhirCoding?.code.utf8.elementsEqual(code.utf8) == true }
        }

        private func one(of positions: [Int], code: String) throws -> Option? {
            guard positions.count <= 1 else {
                throw ResolutionError.ambiguousCode(code: code, optionIDs: positions.map { options[$0].id }.sorted())
            }
            return positions.first.map { options[$0] }
        }
    }

    /// Resolves a native option token as the form does, with the tokens of `options`, compiled once for all the tokens of a
    /// choice: a token is the id of an option, or otherwise the code of exactly one option. Returns the option's position.
    static func position(of token: String, in tokens: ChoiceOptionTokens, options: [Option]) throws -> Int? {
        switch tokens.match(token) {
        case .option(let position):
            return position
        case .ambiguous(let positions):
            throw ResolutionError.ambiguousCode(code: token, optionIDs: positions.map { options[$0].id }.sorted())
        case .none:
            return nil
        }
    }
}
