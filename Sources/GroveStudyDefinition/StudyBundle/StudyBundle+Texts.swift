//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
import GroveFoundation
import GroveLocalization
import ModelsR4


@available(iOS 18, macOS 15, watchOS 11, *)
extension StudyBundle {
    /// The title and the instructions of a component, in all languages in which the bundle has them.
    ///
    /// Every platform has to read the same texts from a bundle, because it stores them with the tasks of the study.
    /// The rules are in `docs/fhir-scheduler/studies.md`.
    package struct ComponentTexts: Hashable, Sendable {
        /// A text in several languages.
        package struct Text: Hashable, Sendable {
            /// The text in the ``ComponentTexts/language`` of the component.
            package let text: String
            /// The translations of the text by the BCP 47 tag of their language, without those that are the same as the text.
            package let translations: [String: String]
        }

        /// The language that the title and the instructions have in common, as a BCP 47 tag.
        package let language: String
        /// The title, or `nil` if the component has none in its ``language``.
        package let title: Text?
        /// The instructions, or `nil` if the component has none in its ``language``.
        package let instructions: Text?

        fileprivate init(language: String, titles: [String: String], instructions: [String: String]) {
            self.language = language
            self.title = Self.text(from: titles, in: language)
            self.instructions = Self.text(from: instructions, in: language)
        }

        /// Creates the texts of a component that has no language of its own. The title decides: US English if there is one, otherwise the first language in
        /// alphabetical order.
        fileprivate init?(titles: [String: String], instructions: [String: String]) {
            let languages = titles.filter { !Self.trimmed($0.value).isEmpty }.keys
            let usEnglish = LocalizationKey.enUS.description
            guard let language = languages.contains(usEnglish) ? usEnglish : languages.min(by: Self.isOrderedBefore) else {
                return nil
            }
            self.init(language: language, titles: titles, instructions: instructions)
        }

        private static func text(from texts: [String: String], in language: String) -> Text? {
            let texts = texts.mapValues(trimmed).filter { !$0.value.isEmpty }
            guard let text = texts[language] else {
                return nil
            }
            // Swift treats different ways of writing a character such as "é" as equal, but other platforms don't.
            return Text(text: text, translations: texts.filter { $0.key != language && !$0.value.unicodeScalars.elementsEqual(text.unicodeScalars) })
        }

        private static func trimmed(_ text: String) -> String {
            text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
        }

        private static func isOrderedBefore(_ lhs: String, _ rhs: String) -> Bool {
            lhs.unicodeScalars.lexicographicallyPrecedes(rhs.unicodeScalars)
        }
    }

    /// The reason why the texts of a component can't be read. They may be there on another device.
    package struct MissingFile: Error, CustomStringConvertible {
        let fileRef: FileReference

        package var description: String {
            "The study bundle has no file '\(fileRef)'."
        }
    }

    private static func texts(of string: FHIRPrimitive<FHIRString>?, in language: String) -> [String: String] {
        guard let string, let text = string.value?.string else {
            return [:]
        }
        return string.translations.merging([language: text]) { $1 }
    }

    private static func texts(of dictionary: LocalizationsDictionary<String>) -> [String: String] {
        Dictionary(dictionary.map { ($0.key.description, $0.value) }) { first, _ in first }
    }

    /// The title and the instructions of a component, in all languages.
    ///
    /// Unlike ``displayTitle(for:in:using:)``, this never replaces a missing translation with another language.
    ///
    /// - Returns: `nil` if the component has no title, or if it is a timed walking test, whose title comes from
    ///     ``TimedWalkingTestConfiguration/displayTitle(in:)``.
    /// - Throws: An error if a file that belongs to the component is missing or can't be read.
    package func texts(for component: StudyDefinition.Component) throws -> ComponentTexts? {
        switch component {
        case .questionnaire(let component):
            guard let questionnaire = try mergedQuestionnaire(for: component.fileRef) else {
                throw MissingFile(fileRef: component.fileRef)
            }
            guard let language = questionnaire.language?.value?.string else {
                return nil
            }
            return ComponentTexts(
                language: language,
                titles: Self.texts(of: questionnaire.title, in: language),
                instructions: Self.texts(of: questionnaire.purpose, in: language)
            )
        case .informational(let component):
            let files = try files(for: component.fileRef)
            guard !files.isEmpty else {
                throw MissingFile(fileRef: component.fileRef)
            }
            let metadata = try files.map { file in
                (file.localization.description, try MarkdownDocument.Metadata(parsing: String(contentsOf: file.url, encoding: .utf8)))
            }
            return ComponentTexts(
                titles: Dictionary(metadata.map { ($0, $1.title ?? "") }) { first, _ in first },
                instructions: Dictionary(metadata.map { ($0, $1["lede"] ?? "") }) { first, _ in first }
            )
        case .customActiveTask(let component):
            return ComponentTexts(
                titles: Self.texts(of: component.activeTask.title),
                instructions: component.activeTask.subtitle.map(Self.texts) ?? [:]
            )
        case .timedWalkingTest, .healthDataCollection:
            return nil
        }
    }
}
