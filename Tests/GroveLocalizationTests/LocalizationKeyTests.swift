//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveLocalization
import Testing

@Suite
struct LocalizationKeyTests {
    @Test(arguments: [
        ("en-US", "en-US"), ("es-419", "es-419"), ("zh-CN", "zh-CN"), ("zh-TW", "zh-TW"), ("zh-HK", "zh-HK"), ("zh-MO", "zh-MO"),
        ("zh-Hant-HK", "zh-HK"), ("zh-Hans-HK", "zh-Hans-HK"), ("sr-RS", "sr-RS"), ("sr-Latn-RS", "sr-Latn-RS"), ("pa-PK", "pa-PK")
    ])
    func descriptionNamesTheScriptOnlyWhereNeeded(identifier: String, description: String) throws {
        #expect(try #require(LocalizationKey(identifier)).description == description)
    }

    @Test(arguments: [
        "en-US", "en-GB", "en-Shaw-GB", "de-AT", "es-419", "pt-PT", "pt-BR", "zh-CN", "zh-SG", "zh-TW", "zh-Hans-TW", "zh-HK", "zh-Hans-HK", "zh-MO",
        "yue-CN", "yue-HK", "sr-RS", "sr-Latn-RS", "sr-ME", "uz-AF", "uz-Cyrl-UZ", "az-IR", "mn-CN", "ug-KZ", "pa-PK", "ha-NE", "ar-EG", "qaa-US"
    ])
    func descriptionReadsBackAsAnEqualKey(identifier: String) throws {
        let key = try #require(LocalizationKey(identifier))
        #expect(LocalizationKey(key.description) == key)
        #expect(LocalizationKey(parsingFilename: "Consent+\(key).md") == key)
        // A region in the language does not count, also not in the description.
        let direct = LocalizationKey(language: Locale(identifier: identifier).language, region: key.region)
        #expect(direct == key)
        #expect(direct.description == key.description)
    }

    @Test
    func regionReplacesTheOneOfTheLanguage() throws {
        let key = LocalizationKey(language: .init(identifier: "es-419"), region: .unitedStates)
        let parsed = try #require(LocalizationKey("es-US"))
        #expect(key == parsed)
        #expect(Set([key, parsed]).count == 1)
        // A custom matching rule sees the language of a key.
        #expect(key.language.region == nil)
        #expect(key.description == "es-US")
        #expect(LocalizationKey(language: .init(identifier: "zh-Hant"), region: .hongKong) == LocalizationKey("zh-HK"))
    }

    @Test
    func storedTranslationsStaySeparate() throws {
        let identifiers = ["zh-HK", "zh-Hans-HK", "zh-TW", "zh-Hans-TW", "sr-RS", "sr-Latn-RS"]
        let texts = LocalizationsDictionary<String>(try identifiers.map { (try #require(LocalizationKey($0)), $0) })
        let stored = try JSONDecoder().decode(LocalizationsDictionary<String>.self, from: JSONEncoder().encode(texts))
        #expect(stored.count == identifiers.count)
        #expect(stored == texts)
    }

    @Test(arguments: [("zh-TW-TW", "zh-TW"), ("pa-PK-PK", "pa-PK"), ("sr-Latn-ME", "sr-ME")])
    func earlierDescriptionsStayReadable(earlier: String, identifier: String) {
        #expect(LocalizationKey(earlier) == LocalizationKey(identifier))
    }
}
