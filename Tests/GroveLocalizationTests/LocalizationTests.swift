//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFoundation
#if os(macOS) || targetEnvironment(macCatalyst)
import HealthKit
#endif
@_spi(Testing) @testable import GroveLocalization
import Testing

// Suite is Skipped on Linux:
// localization methods are unavailable outside Apple platforms
#if canImport(Darwin)
/// How the names of a bundle's `.lproj` folders are written.
enum LocalizationFolderSpelling: CaseIterable {
    /// `en-GB.lproj`
    case hyphen
    /// `en_GB.lproj`
    case underscore
    /// `en-gb.lproj`, as written by `swift build`
    case lowercase
    
    func folderName(for localization: String) -> String {
        switch self {
        case .hyphen:
            localization
        case .underscore:
            localization.replacingOccurrences(of: "-", with: "_")
        case .lowercase:
            localization.lowercased()
        }
    }
}


/// A bundle on disk whose `LANG` text is the name of the localization it comes from.
private final class TemporaryLocalizedBundle {
    static let localizations = ["en", "en-GB", "de", "pt-BR", "zh-Hans", "zh-Hant"]
    
    /// The localization that has to be used for a language.
    static let expectedLocalizations = [
        "pt-BR": "pt-BR",
        "pt": "pt-BR",
        "zh-Hans": "zh-Hans",
        "zh-Hans-CN": "zh-Hans",
        "zh-Hant": "zh-Hant",
        "zh-HK": "zh-Hant",
        "en": "en",
        "en-US": "en",
        "en-GB": "en-GB",
        "en_GB": "en-GB",
        "de-AT": "de",
        "ja": "en"
    ]
    
    let bundle: Bundle
    
    init(spelling: LocalizationFolderSpelling) throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).bundle", directoryHint: .isDirectory)
        for localization in Self.localizations {
            let folder = url.appending(path: "\(spelling.folderName(for: localization)).lproj", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var strings = "\"LANG\" = \"\(localization)\";\n"
            if ["en", "de"].contains(localization) {
                strings += "\"LANG_WITHOUT_REGIONS\" = \"\(localization)\";\n"
            }
            try Data(strings.utf8).write(to: folder.appending(path: "Localizable.strings"))
        }
        bundle = try #require(Bundle(url: url))
    }
    
    deinit {
        try? FileManager.default.removeItem(at: bundle.bundleURL)
    }
}


@Suite
struct LocalizationTests {
    private let allSupportedLanguages: [Locale.Language] = [
        .en, .de, .es, .enGB, .esUS
    ]
    
    @Test
    @available(macOS 15.4, iOS 18.4, tvOS 18.4, watchOS 11.4, visionOS 2.4, *)
    func unsupportedLang() {
        let bundle = Bundle.module
        
        #expect(bundle.localizedString(forKey: "LOCALIZATION_LANG", value: nil, table: nil, localizations: [.en]) == "en")
        #expect(bundle.localizedStringForKeyFallback(key: "LOCALIZATION_LANG", tables: [.default], localizations: [.en]) == "en")
        #expect(bundle.localizedString(forKey: "LOCALIZATION_LANG", value: nil, table: nil, localizations: [.jp]) == "en")
        #expect(bundle.localizedStringForKeyFallback(key: "LOCALIZATION_LANG", tables: [.default], localizations: [.jp]) == "en")
    }
    
    
    @Test
    func preferredLocalizationsSimple() {
        let bundle = Bundle.module
        for lang in [Locale.Language.en, .de, .es] {
            #expect(bundle.preferredLocalizations(from: [lang]) == [lang])
        }
    }
    
    
    @Test
    func preferredLocalizationsSpecializations() {
        let bundle = Bundle.module
        let idents = { ($0 as [Locale.Language]).map(\.minimalIdentifier) }
        #expect(idents(bundle.preferredLocalizations(from: [.enGB])) == idents([.enGB, .en]))
        #expect(idents(bundle.preferredLocalizations(from: [.esUS])) == idents([.esUS, .es]))
        #expect(idents(bundle.preferredLocalizations(from: [.enGB, .en])) == idents([.enGB, .en]))
        #expect(idents(bundle.preferredLocalizations(from: [.en, .enGB])) == idents([.en]))
        #expect(idents(bundle.preferredLocalizations(from: [.fr], limitToPreferences: false)).starts(with: ["fr", "en", "en-GB", "de"]))
        #expect(idents(bundle.preferredLocalizations(from: [.fr, .es], limitToPreferences: false)).starts(with: ["fr", "es", "es-US", "en", "en-GB"]))
        #expect(idents(bundle.preferredLocalizations(from: [.de, .enGB], limitToPreferences: false)).starts(with: ["de", "en-GB", "en"]))
        #expect(idents(bundle.preferredLocalizations(from: [.de], limitToPreferences: false)).starts(with: ["de", "en", "en-GB"]))
    }
    
    
    @Test
    @available(macOS 15.4, iOS 18.4, tvOS 18.4, watchOS 11.4, visionOS 2.4, *)
    func bundleLocalizationUtils0() throws {
        let bundle = Bundle.module
        let key = "LOCALIZATION_LANG"
        for lang in allSupportedLanguages {
            let value1 = bundle.localizedString(forKey: key, value: "NOT_FOUND", table: nil, localizations: [lang])
            let value2 = bundle.localizedStringForKeyFallback(key: key, tables: [], localizations: [lang])
            #expect(value1 == value2, "lang: \(lang.minimalIdentifier)")
        }
    }
    
    
    @Test
    @available(macOS 15.4, iOS 18.4, tvOS 18.4, watchOS 11.4, visionOS 2.4, *)
    func bundleLocalizationUtils1() throws {
        let bundle = Bundle.module
        let key = "LOCALIZATION_LANG_2"
        
        #expect(bundle.localizedString(forKey: key, value: "nil", table: nil, localizations: [.enGB]) == "nil")
        #expect(bundle.localizedString(forKey: key, tables: [.default], localizations: [.enGB]) == "en")
        #expect(bundle.localizedStringForKeyFallback(key: key, tables: [.default], localizations: [.enGB]) == "en")
        
        #expect(bundle.localizedString(forKey: key, value: "nil", table: nil, localizations: [.enGB, .en]) == "nil")
        #expect(bundle.localizedString(forKey: key, tables: [.default], localizations: [.enGB, .en]) == "en")
        #expect(bundle.localizedStringForKeyFallback(key: key, tables: [.default], localizations: [.enGB, .en]) == "en")
        
        #expect(bundle.localizedString(forKey: key, value: "nil", table: nil, localizations: [.en, .enGB]) == "en")
        #expect(bundle.localizedString(forKey: key, tables: [.default], localizations: [.en, .enGB]) == "en")
        #expect(bundle.localizedStringForKeyFallback(key: key, tables: [.default], localizations: [.en, .enGB]) == "en")
        
        #expect(bundle.localizedString(forKey: key, value: "nil", table: nil, localizations: [.de, .en]) == "de")
        #expect(bundle.localizedString(forKey: key, tables: [.default], localizations: [.de, .en]) == "de")
        #expect(bundle.localizedStringForKeyFallback(key: key, tables: [.default], localizations: [.de, .en]) == "de")
        
        #expect(bundle.localizedStringForKeyFallback(key: key, tables: [.default], localizations: [.enGB]) == "en")
        #expect(bundle.localizedStringForKeyFallback(key: key, tables: [.default], localizations: [.enGB, .en]) == "en")
        #expect(bundle.localizedStringForKeyFallback(key: key, tables: [.default], localizations: [.de, .en]) == "de")
    }
    
    
    @Test(arguments: LocalizationFolderSpelling.allCases)
    func fallbackUsesNamesOfLocalizationFolders(spelling: LocalizationFolderSpelling) throws {
        let bundle = try TemporaryLocalizedBundle(spelling: spelling)
        for (language, expected) in TemporaryLocalizedBundle.expectedLocalizations {
            let languages = [Locale.Language(identifier: language)]
            let fallback = bundle.bundle.localizedStringForKeyFallback(key: "LANG", tables: [], localizations: languages)
            #expect(fallback == expected, "\(language)")
            #expect(bundle.bundle.localizedString(forKey: "LANG", tables: [], localizations: languages) == expected, "\(language)")
            if #available(macOS 15.4, iOS 18.4, tvOS 18.4, watchOS 11.4, visionOS 2.4, *) {
                #expect(bundle.bundle.localizedString(forKey: "LANG", value: nil, table: nil, localizations: languages) == expected, "\(language)")
            }
        }
    }
    
    
    @Test(arguments: LocalizationFolderSpelling.allCases)
    func fallbackUsesLanguageIfRegionHasNoTranslation(spelling: LocalizationFolderSpelling) throws {
        let bundle = try TemporaryLocalizedBundle(spelling: spelling)
        for (language, expected) in ["en-GB": "en", "en_GB": "en", "de-AT": "de", "pt-BR": nil] {
            let languages = [Locale.Language(identifier: language)]
            let fallback = bundle.bundle.localizedStringForKeyFallback(key: "LANG_WITHOUT_REGIONS", tables: [], localizations: languages)
            #expect(fallback == expected, "\(language)")
            #expect(
                bundle.bundle.localizedString(forKey: "LANG_WITHOUT_REGIONS", tables: [], localizations: languages) == expected,
                "\(language)"
            )
        }
    }
    
    
    /// Linux has its own matching, which has to select the same localizations as Foundation does here.
    @Test(arguments: [
        TemporaryLocalizedBundle.localizations,
        ["en", "en_GB", "es", "es_419", "pt", "pt_PT", "zh_CN", "zh_HK", "zh_TW"],
        ["de-DE", "en-GB", "es-MX", "fr-CA"],
        ["fr", "de"],
        ["pt", "pt-BR", "en", "en-US", "de", "de-DE"],
        ["de-DE", "de", "en-US", "en", "pt-BR", "pt"],
        // an Info.plist can declare the localizations in another spelling than that of the folders
        ["en-GB", "pt-BR", "zh-Hans", "en", "en_GB", "pt_BR", "zh_Hans"]
    ])
    func linuxLocalizationMatching(names: [String]) {
        let languages = TemporaryLocalizedBundle.expectedLocalizations.keys.map { [$0] }
            + [["en-AU"], ["es"], ["es-US"], ["fr"], ["pt-AO"], ["root"], ["de", "en"], ["en", "en-GB"], ["ja", "de"], []]
        for languages in languages {
            let languages = languages.map { Locale.Language(identifier: $0) }
            let expected = Bundle.preferredLocalizations(from: names, forPreferences: languages.map(\.minimalIdentifier))
            #expect(Bundle.localizationNames(names, for: languages) == expected, "\(languages.map(\.minimalIdentifier))")
        }
    }
    
    
    @Test
    @available(macOS 14.0, macCatalyst 17.0, *)
    func bundleLocalizationUtils2() throws {
        #if os(macOS) || targetEnvironment(macCatalyst)
        let bundle = Bundle(for: HKHealthStore.self)
        let key1 = "STEPS"
        
        #expect(bundle.localizedString(forKey: key1, tables: [.custom("Localizable-DataTypes")], localizations: [.de]) == "Schritte")
        #expect(bundle.localizedStringForKeyFallback(key: key1, tables: [.custom("Localizable-DataTypes")], localizations: [.de]) == "Schritte")
        
        #expect(bundle.localizedString(forKey: key1, tables: [.custom("Localizable-DataTypes")], localizations: [.en]) == "Steps")
        #expect(bundle.localizedStringForKeyFallback(key: key1, tables: [.custom("Localizable-DataTypes")], localizations: [.en]) == "Steps")
        
        #expect(bundle.localizedString(forKey: key1, tables: [.custom("Localizable-DataTypes")], localizations: [.en, .de]) == "Steps")
        #expect(bundle.localizedStringForKeyFallback(key: key1, tables: [.custom("Localizable-DataTypes")], localizations: [.en, .de]) == "Steps")
        
        #expect(bundle.localizedString(forKey: key1, tables: [.custom("Localizable-DataTypes")], localizations: [.de, .en]) == "Schritte")
        #expect(bundle.localizedStringForKeyFallback(key: key1, tables: [.custom("Localizable-DataTypes")], localizations: [.de, .en]) == "Schritte")
        
        for language in ["pt-BR", "zh-Hans", "zh-Hant", "en-GB", "en_GB", "de-AT"] {
            let languages = [Locale.Language(identifier: language)]
            let expected = try #require(bundle.localizedString(forKey: key1, tables: [.custom("Localizable-DataTypes")], localizations: languages))
            #expect(
                bundle.localizedStringForKeyFallback(key: key1, tables: [.custom("Localizable-DataTypes")], localizations: languages) == expected,
                "\(language)"
            )
        }
        #endif
    }
    
    
    @Test
    func localizedStringResourceUtil() {
        let resource = LocalizedStringResource(
            "HELLO_WORLD",
            defaultValue: "HELLO_WORLD",
            bundle: .atURL(from: .module)
        )
        #expect(resource.localizedString(for: .init(identifier: "en_US")) == "Hello, World!")
        #expect(resource.localizedString(for: .init(identifier: "de_DE")) == "Hallo, Welt!")
    }
    
    
    @Test
    func localizationKeys() throws {
        #expect(Locale(identifier: "en-UK") == Locale(identifier: "en-GB"))
        #expect(Locale(identifier: "en-UK").identifier == "en-GB")
        #expect(LocalizationKey(locale: .init(identifier: "de_DE"))?.description == "de-DE")
        #expect(LocalizationKey(locale: .init(identifier: "de-DE"))?.description == "de-DE")
        #expect(LocalizationKey(locale: .init(identifier: "en-US"))?.description == "en-US")
        #expect(LocalizationKey(locale: .init(identifier: "en-UK"))?.description == "en-GB")
        #expect(LocalizationKey(locale: .init(identifier: "en-GB"))?.description == "en-GB")
        #expect(LocalizationKey(locale: .init(identifier: "en-DE"))?.description == "en-DE")
        #expect(LocalizationKey(locale: .init(identifier: "es_DE"))?.description == "es-DE")
    }
    
    @Test
    func localizationKeyParsing() {
        #expect(Locale(identifier: "en-UK").language == .enGB)
        #expect(Locale(identifier: "en-UK").region == .unitedKingdom)
        #expect(Locale(identifier: "en-UK").region?.isISORegion == true)
        #expect(LocalizationKey("en-UK") == LocalizationKey(language: .en, region: .unitedKingdom))
        #expect(LocalizationKey("en-GB") == LocalizationKey(language: .en, region: .unitedKingdom))
    }
    
    @Test
    func localizationKeyEquality() throws {
        let keys = [
            LocalizationKey(language: .init(identifier: "en"), region: .unitedKingdom),
            try #require(LocalizationKey("en-UK")),
            try #require(LocalizationKey("en-GB"))
        ]
        for key1 in keys {
            for key2 in keys {
                #expect(key1 == key2)
                #expect(key2 == key1)
                #expect(key1.region == key2.region)
                #expect(key2.region == key1.region)
                #expect(key1.language.isEquivalent(to: key2.language))
                #expect(key2.language.isEquivalent(to: key1.language))
            }
        }
        for _ in 0..<5_000 {
            #expect(Set(keys).count == 1)
        }
    }

    @Test
    func localizationKeyCodableRoundTrip() throws {
        let key = try #require(LocalizationKey("en-US"))
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let data = try encoder.encode(key)
        let decoded = try decoder.decode(LocalizationKey.self, from: data)
        #expect(decoded == key)
        #expect(decoded.description == "en-US")
    }

    @Test
    func localizationKeyCodableEncodesAsString() throws {
        let key = try #require(LocalizationKey("de-DE"))
        let data = try JSONEncoder().encode(key)
        let jsonString = try #require(String(data: data, encoding: .utf8))
        #expect(jsonString == "\"de-DE\"")
    }

    @Test
    func localizationKeyCodableDecodesFromString() throws {
        let data = Data("\"es-US\"".utf8)
        let key = try JSONDecoder().decode(LocalizationKey.self, from: data)
        #expect(key == LocalizationKey("es-US"))
    }

    @Test
    func localizationKeyCodableInvalidStringThrows() throws {
        let data = Data("\"invalid\"".utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LocalizationKey.self, from: data)
        }
    }
    
    
    @Test
    func localizationKeyScoring() {
        let esUS = LocalizationKey(language: .es, region: .unitedStates)
        #expect(esUS.description == "es-US")
        let es419 = LocalizationKey(language: .es, region: .latinAmerica)
        #expect(es419.description == "es-419")
        let es419US = LocalizationKey(language: .init(identifier: "es-419"), region: .unitedStates)
        #expect(es419US.description == "es-419-US")
        let esES = LocalizationKey(language: .es, region: .spain)
        #expect(esES.description == "es-ES")
        #expect(es419.score(against: Locale.esUS, using: .requirePerfectMatch) == 0)
        #expect(es419.score(against: Locale.Language.esUS, using: .requirePerfectMatch) == 0)
        #expect(esUS.score(against: Locale.Language(identifier: "es-419"), using: .requirePerfectMatch) == 0)
        #expect(esUS.score(against: .es, using: .requirePerfectMatch) == 0.9)
        #expect(esES.score(against: .es, using: .requirePerfectMatch) == 0.9)
    }
}


extension Locale.Language {
    // swiftlint:disable identifier_name
    fileprivate static let en = Self(identifier: "en")
    fileprivate static let de = Self(identifier: "de")
    fileprivate static let fr = Self(identifier: "fr")
    fileprivate static let es = Self(identifier: "es")
    fileprivate static let jp = Self(identifier: "jp")
    fileprivate static let enGB = Self(identifier: "en-GB")
    fileprivate static let esUS = Self(identifier: "es-US")
    // swiftlint:enable identifier_name
}

#endif
