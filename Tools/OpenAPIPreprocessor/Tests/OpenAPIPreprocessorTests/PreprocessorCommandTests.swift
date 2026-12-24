//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import OpenAPIPreprocessor
import Testing


@Suite("Command")
struct PreprocessorCommandTests {
    @Test("A full commit hash and an output file are accepted")
    func parsesArguments() throws {
        let commit = String(repeating: "0a", count: 20)
        let command = try PreprocessorCommand.parse([commit, "openapi.yaml"])
        #expect(command.commit == commit)
        #expect(command.output == "openapi.yaml")
    }

    @Test("Anything but a full commit hash is rejected", arguments: ["main", "0a0a0a0", String(repeating: "0A", count: 20)])
    func rejectsInvalidCommits(commit: String) {
        #expect(throws: (any Error).self) {
            try PreprocessorCommand.parse([commit, "openapi.yaml"])
        }
    }
}
