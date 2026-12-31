//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


#if os(macOS) // macro tests can only be run on the host machine
import GroveSchedulerMacros
import SwiftSyntaxMacroExpansion
import SwiftSyntaxMacros
import SwiftSyntaxMacrosGenericTestSupport
import Testing


@Suite
struct UserInfoEntryMacroTests {
    /// - Parameters:
    ///   - declaration: What the macro is attached to, in an extension of the user info.
    ///   - expansion: What it becomes, or `nil` if there is an error.
    ///   - message: The error.
    private func expect(
        _ declaration: String,
        becomes expansion: String,
        message: String? = nil,
        column: Int = 5,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        assertMacroExpansion(
            "extension TaskDefinition.UserInfo {\n    \(declaration)\n}",
            expandedSource: "extension TaskDefinition.UserInfo {\n\(expansion)\n}",
            diagnostics: message.map { [DiagnosticSpec(message: $0, line: 2, column: column)] } ?? [],
            macroSpecs: ["UserInfoEntry": MacroSpec(type: UserInfoEntryMacro.self)],
            failureHandler: { Issue.record("\($0.message)", sourceLocation: sourceLocation) }
        )
    }

    private func accessors(_ value: String, default defaultValue: String? = nil) -> String {
        let getter = if let defaultValue {
            """
                        if let value = self\(value) {
                            return value
                        }
                        return \(defaultValue)
            """
        } else {
            "            self\(value)"
        }
        return " {\n        get {\n\(getter)\n        }\n        set {\n            self\(value) = newValue\n        }\n    }"
    }

    @Test
    func propertiesReadAndWriteTheirValue() {
        expect("@UserInfoEntry var device: Device?", becomes: "    var device: Device?" + accessors(#"["device", as: (Device).self]"#))
        expect("@UserInfoEntry public var `default`: [Int]?", becomes: "    public var `default`: [Int]?" + accessors(#"["default", as: ([Int]).self]"#))
        expect("@UserInfoEntry(key: nil) var a: A.B?", becomes: "    var a: A.B?" + accessors(#"["a", as: (A.B).self]"#))
        expect(#"@UserInfoEntry(key: "dosage-plan") var plan: Plan?"#, becomes: "    var plan: Plan?" + accessors(#"["dosage-plan", as: (Plan).self]"#))
        expect(#"@UserInfoEntry(key: "groesse") var größe: Int?"#, becomes: "    var größe: Int?" + accessors(#"["groesse", as: (Int).self]"#))
    }

    @Test
    func defaultValueIsUsedIfThereIsNone() {
        expect("@UserInfoEntry var attempts: Int = 3", becomes: "    var attempts: Int" + accessors(#"["attempts", as: (Int).self]"#, default: "3"))
        expect("@UserInfoEntry var device: Device? = .cuff", becomes: "    var device: Device?" + accessors(#"["device", as: (Device).self]"#, default: ".cuff"))
        expect("@UserInfoEntry var isOn: Bool = a && b", becomes: "    var isOn: Bool" + accessors(#"["isOn", as: (Bool).self]"#, default: "a && b"))
    }

    /// An `if` can only be the whole expression that is returned.
    @Test
    func defaultValueCanBeACondition() {
        expect(
            "@UserInfoEntry var a: Int = if b { 1 } else { 3 }",
            becomes: "    var a: Int" + accessors(#"["a", as: (Int).self]"#, default: "if b {\n                1\n            } else {\n                3\n            }")
        )
    }

    @Test
    func mistakesAreReported() {
        expect("@UserInfoEntry let a: Int?", becomes: "    let a: Int?", message: "'@UserInfoEntry' can only be applied to a single 'var'.")
        expect("@UserInfoEntry var a = 3", becomes: "    var a = 3", message: "The property needs a type.", column: 24)
        expect("@UserInfoEntry var a: Int", becomes: "    var a: Int", message: "The property needs a type that ends with '?', or a default value.", column: 24)
        expect(
            #"@UserInfoEntry(key: "a b") var a: Int?"#,
            becomes: "    var a: Int?",
            message: "A key can only contain ASCII characters without spaces.",
            column: 25
        )
        expect(#"@UserInfoEntry(key: "") var a: Int?"#, becomes: "    var a: Int?", message: "A key can only contain ASCII characters without spaces.", column: 25)
        expect(#"@UserInfoEntry(key: "\(b)") var a: Int?"#, becomes: "    var a: Int?", message: "The key has to be a text without interpolations.", column: 25)
        expect(
            "@UserInfoEntry var größe: Int?",
            becomes: "    var größe: Int?",
            message: "The name isn't a valid key, because it contains more than ASCII characters. Set a key with 'key:'.",
            column: 24
        )
    }

    @Test
    func onlyExtensionsCanHaveSuchProperties() {
        assertMacroExpansion(
            "struct A {\n    @UserInfoEntry var a: Int?\n}",
            expandedSource: "struct A {\n    var a: Int?\n}",
            diagnostics: [
                DiagnosticSpec(message: "'@UserInfoEntry' can only be applied to a 'var' in an extension of 'TaskDefinition.UserInfo'.", line: 2, column: 5)
            ],
            macroSpecs: ["UserInfoEntry": MacroSpec(type: UserInfoEntryMacro.self)],
            failureHandler: { Issue.record("\($0.message)") }
        )
    }
}
#endif
