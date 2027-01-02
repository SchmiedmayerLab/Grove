//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveQuestionnaire
import ModelsR4


/// How deep the FHIR elements that custom code or a caller writes may nest. FHIRModels encodes a resource recursively, so
/// an element nested without bound, such as a long chain of extensions, would exhaust the stack where the resource is
/// encoded.
enum FHIRElementNesting {
    /// A value still to walk, with the elements and response items that enclose it.
    private struct Pending {
        let value: Any
        let elements: Int
        let items: Int
    }

    /// The most elements, extensions included, that may enclose each other in one value, not counting response items and
    /// answers.
    static let maximumDepth = 8

    /// Whether `value` nests elements deeper than ``maximumDepth``, or response items deeper than
    /// ``GroveQuestionnaire/Questionnaire/maximumItemNesting``. The walk is iterative and depth first, and stops at the
    /// first element or item beyond its limit, so a value beyond them is not walked further.
    static func isTooDeep(_ value: Any) -> Bool {
        var pending = [Pending(value: value, elements: 0, items: 0)]
        while let next = pending.popLast() {
            let (value, elements, items) = (next.value, next.elements, next.items)
            let mirror = Mirror(reflecting: value)
            // An optional holds its value without being an element itself.
            if mirror.displayStyle == .optional {
                pending += mirror.children.map { Pending(value: $0.value, elements: elements, items: items) }
                continue
            }
            var elementDepth = elements
            var itemDepth = items
            if value is QuestionnaireResponseItem {
                itemDepth += 1
                guard itemDepth <= GroveQuestionnaire.Questionnaire.maximumItemNesting else {
                    return true
                }
            } else if value is any ElementReadOnly, !(value is QuestionnaireResponseItemAnswer) {
                elementDepth += 1
                guard elementDepth <= maximumDepth else {
                    return true
                }
            }
            var current: Mirror? = mirror
            while let reflected = current {
                pending += reflected.children.map { Pending(value: $0.value, elements: elementDepth, items: itemDepth) }
                current = reflected.superclassMirror
            }
        }
        return false
    }
}
