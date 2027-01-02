//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import ModelsR4


/// How deep the FHIR elements that custom code writes may nest. FHIRModels encodes a resource recursively, so an element
/// nested without bound, such as a long chain of extensions, would exhaust the stack where the resource is encoded.
enum FHIRElementNesting {
    /// The most elements, extensions included, that may enclose each other in what custom code writes for one item, not
    /// counting response items and answers, whose nesting ``GroveQuestionnaire/Questionnaire/maximumItemNesting`` bounds.
    static let maximumDepth = 8

    /// Whether `value` nests elements deeper than ``maximumDepth``. The walk is iterative and stops at the first element
    /// beyond the limit.
    static func isTooDeep(_ value: Any) -> Bool {
        var pending: [(value: Any, depth: Int)] = [(value, 0)]
        while let (value, depth) = pending.popLast() {
            var childDepth = depth
            if value is any Element, !(value is QuestionnaireResponseItem), !(value is QuestionnaireResponseItemAnswer) {
                childDepth += 1
                guard childDepth <= maximumDepth else {
                    return true
                }
            }
            var mirror: Mirror? = Mirror(reflecting: value)
            while let current = mirror {
                for child in current.children {
                    pending.append((child.value, childDepth))
                }
                mirror = current.superclassMirror
            }
        }
        return false
    }
}
