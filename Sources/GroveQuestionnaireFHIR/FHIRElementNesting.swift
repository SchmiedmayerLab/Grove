//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FMCore
import Foundation
import GroveQuestionnaire
import ModelsR4


/// How deep a written resource may nest. FHIRModels reads a resource only to a depth of
/// `JSONDecoder.fhirModelsDefaultMaxDepth` coding-path components, and encodes it recursively, so elements that custom code
/// or a caller nests without bound, such as a long chain of extensions, would give a resource no default decoder reads, or
/// exhaust the stack where it is encoded.
@available(iOS 18, macOS 15, watchOS 11, *)
enum FHIRElementNesting {
    /// A value still to walk, at its coding-path depth, with the linkId of the innermost item that holds it.
    private struct Pending {
        let value: Any
        let depth: Int
        let linkId: String?
    }

    /// An element deeper than ``maximumDepth``.
    struct TooDeep: Equatable {
        /// The linkId of the innermost item that holds the element, or `nil` for one outside the items.
        let linkId: String?
    }

    /// The most coding-path components from the resource to an element in it: FHIRModels' default decoding limit.
    static let maximumDepth = JSONDecoder.fhirModelsDefaultMaxDepth

    /// The first element of `resource` whose coding path, as FHIRModels encodes it, has more than ``maximumDepth``
    /// components, or `nil` if there is none.
    ///
    /// A property and an array index each add a component; an optional or a choice of types adds none, and a primitive's
    /// extensions lie beneath its `_name` key, which takes the place of its name. The walk is iterative and depth first, and
    /// stops at the first element beyond the limit, so a value beyond it is not walked further.
    static func firstTooDeep(in resource: any ModelsR4.Resource) -> TooDeep? {
        var pending = [Pending(value: resource, depth: 0, linkId: nil)]
        while let next = pending.popLast() {
            let value = next.value
            // A primitive's value holds no element.
            if value is any FHIRPrimitiveType || value is String {
                continue
            }
            var linkId = next.linkId
            if let item = value as? QuestionnaireResponseItem {
                linkId = item.linkId.value?.string
            } else if let item = value as? QuestionnaireItem {
                linkId = item.linkId.value?.string
            }
            // FHIRModels checks the depth where it decodes an element or a resource; a primitive's `_name` object is
            // neither, and its extensions are elements.
            if value is any ElementReadOnly || value is any ModelsR4.Resource {
                guard next.depth <= maximumDepth else {
                    return TooDeep(linkId: linkId)
                }
            }
            let mirror = Mirror(reflecting: value)
            let childDepth = switch mirror.displayStyle {
            case .optional, .enum: next.depth
            default: next.depth + 1
            }
            var current: Mirror? = mirror
            while let reflected = current {
                pending += reflected.children.map { Pending(value: $0.value, depth: childDepth, linkId: linkId) }
                current = reflected.superclassMirror
            }
        }
        return nil
    }

    /// Whether `items` nest deeper than `levels` levels, the first level being 1, counting items beneath items and beneath
    /// answers. The walk is depth first and stops at the first item beyond the limit.
    static func nest(_ items: [QuestionnaireResponseItem], deeperThan levels: Int) -> Bool {
        var pending = items.map { ($0, 1) }
        while let (item, level) = pending.popLast() {
            let answers = item.answer ?? []
            guard level < levels else {
                // At the deepest level, any item beneath this one is too deep.
                if !(item.item ?? []).isEmpty || answers.contains(where: { !($0.item ?? []).isEmpty }) {
                    return true
                }
                continue
            }
            pending += (item.item ?? []).map { ($0, level + 1) }
            for answer in answers {
                pending += (answer.item ?? []).map { ($0, level + 1) }
            }
        }
        return false
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireResponse {
    /// Refuses a response with an element deeper than FHIRModels reads: custom code and the caller write elements as they
    /// choose.
    func refuseElementsFHIRModelsCannotRead() throws {
        if let tooDeep = FHIRElementNesting.firstTooDeep(in: self) {
            let place = tooDeep.linkId.map { "item '\($0)'" } ?? "the response outside its items"
            throw FHIRResponseConversionError(
                "The elements of \(place) nest deeper than the \(FHIRElementNesting.maximumDepth) levels FHIRModels reads"
            )
        }
    }
}
