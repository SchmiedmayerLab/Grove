//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import OpenAPIPreprocessor
import Testing


/// Expects `transformation` to turn the specification `input` into `output`, including the order of the keys.
func expect(
    _ input: String,
    becomes output: String,
    sourceLocation: SourceLocation = #_sourceLocation,
    after transformation: (inout Specification) -> Void
) throws {
    var specification = try Specification(yaml: input)
    transformation(&specification)
    #expect(specification.root == (try Specification(yaml: output).root), sourceLocation: sourceLocation)
}
