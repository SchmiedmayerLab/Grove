//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// One counter per synchronous lowering, decoding or validation traversal, shared across child calls.
/// The local decoder's userInfo requires Sendable. The counter is confined to that decoder/traversal.
final class FHIRPathPlanBudget: @unchecked Sendable {
    private var nodes = 0
    private var depth = 0

    func enter() throws {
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

    func leave() {
        depth -= 1
    }
}


/// Finite compiler and artifact limits, independent of the evaluator's repeat work budget.
enum FHIRPathPlanLimits {
    static let sourceBytes = 65_536
    static let tokens = 8_192
    static let parserRecursionTokens = 128
    static let parserStructureTokens = 512
    static let parserNestingCost = 64
    static let parserScopeCost = 5
    static let parseTreeNodes = 32_768
    static let parseTreeDepth = 384
    static let nodes = 2_048
    static let depth = 64
    static let artifactBytes = 524_288
    static let jsonDepth = 384
    static let jsonContainers = 16_384

    static func checkTokenBytes(_ text: String) throws {
        try Task.checkCancellation()
        guard text.utf8.prefix(sourceBytes + 1).count <= sourceBytes else {
            throw exceeded("token byte")
        }
    }

    static func exceeded(_ limit: String) -> FHIRPathEvaluationError {
        .unsupported("FHIRPath expression plan \(limit) limit exceeded")
    }
}
