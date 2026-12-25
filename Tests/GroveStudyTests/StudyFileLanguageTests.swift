//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveLocalization
@_spi(APISupport)
@testable import GroveStudyDefinition
import Testing


@Suite
struct StudyFileLanguageTests {
    private static let english = Locale(identifier: "en_US")
    private static let article = StudyBundle.FileReference(category: .informationalArticle, filename: "Welcome", fileExtension: "md")
    private static let questionnaire = StudyBundle.FileReference(category: .questionnaire, filename: "Survey", fileExtension: "json")
    private static let consent = StudyBundle.FileReference(category: .consent, filename: "Consent", fileExtension: "md")
    
    private static var components: [StudyDefinition.Component] {
        [.informational(.init(id: UUID(), fileRef: article)), .questionnaire(.init(id: UUID(), fileRef: questionnaire))]
    }
    
    private static func articleText(title: String) -> String {
        "---\nid: A5958A33-D93E-49D5-A0C6-3708CA97D431\ntitle: \(title)\n---\n"
    }
    
    private static func file(
        _ fileRef: StudyBundle.FileReference, _ localization: String, _ contents: String
    ) throws -> StudyBundle.FileResourceInput {
        try StudyBundle.FileResourceInput(fileRef: fileRef, localization: #require(LocalizationKey(localization)), contents: contents)
    }
    
    /// Writes a study with the components and files, and passes its bundle to `body`.
    private static func withBundle(
        components: [StudyDefinition.Component],
        files: [StudyBundle.FileResourceInput],
        _ body: (StudyBundle) throws -> Void
    ) throws {
        let bundleUrl = URL.temporaryDirectory.appending(
            component: "\(UUID().uuidString).\(StudyBundle.fileExtension)",
            directoryHint: .isDirectory
        )
        defer {
            try? FileManager.default.removeItem(at: bundleUrl)
        }
        let definition = StudyDefinition(
            studyRevision: 0,
            metadata: .init(
                id: UUID(),
                title: .init(),
                explanationText: .init(),
                shortExplanationText: .init(),
                participationCriterion: true
            ),
            components: components,
            componentSchedules: []
        )
        try body(try StudyBundle.writeToDisk(at: bundleUrl, definition: definition, files: files))
    }
    
    private static func questionnaireText(language: String, title: String) -> String {
        """
        {
          "resourceType": "Questionnaire", "id": "survey", "language": "\(language)", "status": "active", "title": "\(title)",
          "item": [{"linkId": "intro", "type": "display", "text": "\(title)"}]
        }
        """
    }
    
    @Test
    func aStudyInGermanAloneIsValidAndShownInEnglishLocales() throws {
        try Self.withBundle(components: Self.components, files: [
            Self.file(Self.article, "de-DE", Self.articleText(title: "Willkommen")),
            Self.file(Self.questionnaire, "de-DE", Self.questionnaireText(language: "de-DE", title: "Umfrage"))
        ]) { bundle in
            let isValid: Bool = bundle.studyDefinition.validate(in: bundle)
            #expect(isValid)
            #expect(bundle.studyDefinition.components.map { bundle.displayTitle(for: $0, in: Self.english) } == ["Willkommen", "Umfrage"])
            #expect(bundle.resolve(Self.article, in: Self.english)?.lastPathComponent == "Welcome+de-DE.md")
            #expect(bundle.resolve(Self.questionnaire, in: Self.english)?.lastPathComponent == "Survey+de-DE.json")
        }
    }
    
    @Test
    func aFileMissingInEveryLanguageIsInvalid() throws {
        let other = StudyBundle.FileReference(category: .questionnaire, filename: "Other", fileExtension: "json")
        let files = try [Self.file(other, "de-DE", Self.questionnaireText(language: "de-DE", title: "Umfrage"))]
        try Self.withBundle(components: [Self.components[1]], files: files) { bundle in
            let isValid: Bool = bundle.studyDefinition.validate(in: bundle)
            #expect(!isValid)
            #expect(bundle.resolve(Self.questionnaire, in: Self.english) == nil)
        }
        #expect(throws: StudyBundle.CreateBundleError.self) {
            try Self.withBundle(components: [Self.components[0]], files: files) { _ in }
        }
    }
    
    @Test
    func aFileInTheRequestedOrFallbackLanguageComesFirst() throws {
        let localizations = ["en-NZ", "de-CA", "fr-FR", "en-GB", "es-CA", "fr-BE", "en-AU", "en-CA"]
        let files = try localizations.map { try Self.file(Self.article, $0, Self.articleText(title: $0)) }
        try Self.withBundle(components: [Self.components[0]], files: files) { bundle in
            // Several English files suit each of these locales equally. A file that only shares the region does not come before them.
            for locale in ["en_US", "it_IT", "it_CA"] {
                #expect(bundle.resolve(Self.article, in: Locale(identifier: locale))?.lastPathComponent == "Welcome+en-AU.md", "\(locale)")
            }
            #expect(bundle.resolve(Self.article, in: Locale(identifier: "fr_CA"))?.lastPathComponent == "Welcome+fr-BE.md")
            #expect(bundle.resolve(Self.article, in: Locale(identifier: "de_DE"))?.lastPathComponent == "Welcome+de-CA.md")
        }
    }
    
    @Test
    func aStrictLookupAndTheConsentStayInTheRequestedLanguage() throws {
        try Self.withBundle(components: [Self.components[1]], files: [
            Self.file(Self.questionnaire, "de-DE", Self.questionnaireText(language: "de-DE", title: "Umfrage")),
            Self.file(Self.consent, "de-DE", "# Einwilligung")
        ]) { bundle in
            #expect(bundle.resolve(Self.questionnaire, in: Self.english, fallback: nil) == nil)
            #expect(bundle.resolve(Self.questionnaire, in: Self.english, using: .requirePerfectMatch) == nil)
            #expect(bundle.resolve(Self.questionnaire, in: Self.english, using: .custom { _, _ in 0 }) == nil)
            #expect(bundle.consentText(for: Self.consent, in: Self.english, fallbackLocale: .enUS) == nil)
        }
    }
}
