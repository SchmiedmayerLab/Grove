//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRScheduler
import GroveLocalization


/// The string catalog in one release of an app, in the form in which Xcode puts it into the app.
@available(iOS 18, macOS 15, watchOS 11, *)
struct StringCatalog: ~Copyable {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle", isDirectory: true)

    /// Creates a catalog.
    ///
    /// - Parameters:
    ///   - languages: The texts by their key, for each language. A text that isn't translated is missing, as in a compiled catalog.
    ///   - plurals: The plural forms of texts that contain one whole number, by their key, for each language. A form has a name such as `one` or `other`.
    ///   - table: The name of the catalog.
    ///   - developmentLanguage: The language of the texts in the code.
    init(
        _ languages: [String: [String: String]],
        plurals: [String: [String: [String: String]]] = [:],
        table: String = "Localizable",
        developmentLanguage: String? = "en"
    ) throws {
        for (language, texts) in languages {
            try PropertyListEncoder().encode(texts).write(to: try file(table + ".strings", for: language))
        }
        for (language, texts) in plurals {
            let entries = texts.mapValues { forms in
                let rule = ["NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld"]
                return ["NSStringLocalizedFormatKey": "%#@value@", "value": forms.merging(rule) { $1 }] as [String: Any]
            }
            let data = try PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0)
            try data.write(to: try file(table + ".stringsdict", for: language))
        }
        var info = ["CFBundleIdentifier": "org.example.\(UUID().uuidString)"]
        info["CFBundleDevelopmentRegion"] = developmentLanguage
        try PropertyListEncoder().encode(info).write(to: directory.appendingPathComponent("Info.plist", isDirectory: false))
    }

    /// Where a file of a language is. Creates the folder of the language.
    private func file(_ name: String, for language: String) throws -> URL {
        let folder = directory.appendingPathComponent(language + ".lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(name, isDirectory: false)
    }

    func text(_ key: String.LocalizationValue, table: String? = nil) -> TaskDefinition.Text {
        TaskDefinition.Text(localized: LocalizedStringResource(key, table: table, bundle: .atURL(directory)))
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }
}
