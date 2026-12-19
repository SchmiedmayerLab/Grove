//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime
import Foundation
import Synchronization


@available(iOS 18, macOS 15, watchOS 11, *)
enum StaticInvariantPlans {
    private struct Key: Hashable, Sendable {
        let sha256: String
        let allowResource: Bool
    }

    private static let plans = Mutex<[Key: FHIRPathExpressionPlan]>([:])

    static func evaluate(
        _ projected: FHIRPathNode, base64: String, sha256: String, allowResource: Bool = false
    ) throws -> Bool {
        try Task.checkCancellation()
        let key = Key(sha256: sha256, allowResource: allowResource)
        let plan = try plans.withLock { cache in
            if let cached = cache[key] {
                return cached
            }
            guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
                throw FHIRPathEvaluationError.malformedExpression("Invalid generated invariant plan")
            }
            let decoded = try FHIRPathExpressionPlan.decodeVerified(
                data, expectedSHA256: sha256, allowedConstants: allowResource ? ["resource"] : []
            )
            cache[key] = decoded
            return decoded
        }
        guard let utc = TimeZone(secondsFromGMT: 0) else {
            throw FHIRPathEvaluationError.unsupported("Missing invariant clock")
        }
        let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 0), timeZone: utc)
        let focus = FHIRPathValue.object(projected)
        let context = FHIRPathEvaluationContext(
            focus: [focus], constants: allowResource ? ["resource": [focus]] : [:], clock: clock
        )
        let results = try plan.evaluate(context: context)
        try Task.checkCancellation()
        guard case .boolean(let passed)? = results.first, results.count == 1 else {
            throw FHIRPathEvaluationError.unsupported("Non-boolean invariant result")
        }
        return passed
    }
}
