//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathParser
import Foundation


@main
enum StaticPlanCompiler {
    static func main() throws {
        guard #available(iOS 18, macOS 15, watchOS 11, *) else {
            throw FHIRPathEvaluationError.unsupported("Static FHIRPath plans require the current evaluator")
        }
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard arguments.isEmpty || arguments == ["--allow-resource"] else {
            throw FHIRPathEvaluationError.malformedExpression("Invalid static compiler arguments")
        }
        var source = Data()
        while source.count <= 65_536,
              let chunk = try FileHandle.standardInput.read(upToCount: 65_537 - source.count), !chunk.isEmpty {
            source.append(chunk)
        }
        guard source.count <= 65_536, let expression = String(data: source, encoding: .utf8) else {
            throw FHIRPathEvaluationError.malformedExpression("Invalid static expression source")
        }
        let plan = try FHIRPathExpression.parse(expression).plan
        try plan.validateSupportedSyntax(allowedConstants: arguments.isEmpty ? [] : ["resource"])
        try FileHandle.standardOutput.write(contentsOf: plan.encoded())
    }
}
