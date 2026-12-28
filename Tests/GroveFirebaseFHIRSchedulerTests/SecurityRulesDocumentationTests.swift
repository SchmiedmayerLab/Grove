//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing


@Suite
struct SecurityRulesDocumentationTests {
    /// Apps copy the rules from the documentation, so they have to be the ones that are tested.
    @Test
    func documentationShowsTheTestedRules() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let article = root.appending(path: "Sources/GroveFirebaseFHIRScheduler/GroveFirebaseFHIRScheduler.docc/Security-Rules.md")
        let rules = root.appending(path: "Tests/GroveFirebaseTests/UITests/firestore.rules")
        let blocks = try String(contentsOf: article, encoding: .utf8).components(separatedBy: "\n```\n")
        let documented = try #require(blocks.first { $0.contains("function schedulerCreates") })
        func lines(_ text: String) -> [String] {
            text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        #expect(lines(try String(contentsOf: rules, encoding: .utf8)).joined(separator: "\n").contains(lines(documented).joined(separator: "\n")))
    }
}
