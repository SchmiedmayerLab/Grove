//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// One counter per synchronous lowering, decoding or validation traversal, shared across child calls.
/// The local decoder's userInfo requires Sendable. The counter is confined to that decoder/traversal.
package final class FHIRPathPlanBudget: @unchecked Sendable {
    private var nodes = 0
    private var depth = 0

    package init() {}

    package func enter() throws {
        try Task.checkCancellation()
        guard nodes < FHIRPathPlanLimits.nodes else {
            throw FHIRPathPlanLimits.exceeded("node")
        }
        guard depth < FHIRPathPlanLimits.depth else {
            throw FHIRPathPlanLimits.exceeded("depth")
        }
        nodes += 1
        depth += 1
    }

    package func leave() {
        depth -= 1
    }
}


/// Finite compiler and artifact limits, independent of the evaluator's repeat work budget.
package enum FHIRPathPlanLimits {
    package static let sourceBytes = 65_536
    package static let tokens = 8_192
    package static let parserRecursionTokens = 128
    package static let parserStructureTokens = 512
    package static let parserNestingCost = 64
    package static let parserScopeCost = 5
    package static let parseTreeNodes = 32_768
    package static let parseTreeDepth = 384
    static let nodes = 2_048
    package static let depth = 64
    static let artifactBytes = 524_288
    static let jsonDepth = 384
    static let jsonContainers = 16_384

    static func checkTokenBytes(_ text: String) throws {
        try Task.checkCancellation()
        guard text.utf8.prefix(sourceBytes + 1).count <= sourceBytes else {
            throw exceeded("token byte")
        }
    }

    package static func exceeded(_ limit: String) -> FHIRPathEvaluationError {
        .unsupported("FHIRPath expression plan \(limit) limit exceeded")
    }
}
