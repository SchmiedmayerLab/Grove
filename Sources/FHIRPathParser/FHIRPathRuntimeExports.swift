//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import FHIRPathRuntime


// Preserve the public parser API while static consumers depend only on the runtime.
/// Portable executable expression plan.
public typealias FHIRPathExpressionPlan = FHIRPathRuntime.FHIRPathExpressionPlan
/// Value in a FHIRPath evaluation collection.
public typealias FHIRPathValue = FHIRPathRuntime.FHIRPathValue
/// FHIRPath data node.
public typealias FHIRPathNode = FHIRPathRuntime.FHIRPathNode
/// FHIRPath singleton boolean result, including empty.
public typealias FHIRPathBoolean = FHIRPathRuntime.FHIRPathBoolean
/// Error during FHIRPath expression evaluation.
public typealias FHIRPathEvaluationError = FHIRPathRuntime.FHIRPathEvaluationError
/// Caller-provided instant and zone for FHIRPath expressions.
public typealias FHIRPathClock = FHIRPathRuntime.FHIRPathClock

/// Input focus and environment for FHIRPath evaluation.
@available(iOS 18, macOS 15, watchOS 11, *)
public typealias FHIRPathEvaluationContext = FHIRPathRuntime.FHIRPathEvaluationContext

@available(iOS 18, macOS 15, watchOS 11, *)
package typealias FHIRPathDescendantsCache = FHIRPathRuntime.FHIRPathDescendantsCache
