//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire
import ModelsR4


/// How deep the elements of a written resource may nest. FHIRModels encodes a resource recursively, so elements that custom
/// code or a caller nests without bound, such as a long chain of extensions, would exhaust the stack of the thread that
/// encodes it, and FHIRModels reads a resource only to a depth of `JSONDecoder.fhirModelsDefaultMaxDepth` (64) coding-path
/// components.
@available(iOS 18, macOS 15, watchOS 11, *)
enum FHIRElementNesting {
    /// A value still to walk, with the elements that enclose it within its item and the linkId of that item.
    private struct Pending {
        let value: Any
        let elements: Int
        let linkId: String?
    }

    /// An element beyond ``maximumDepth``.
    struct TooDeep: Equatable {
        /// The linkId of the innermost item that holds the element, or `nil` for one outside the items.
        let linkId: String?
    }

    /// The most elements within each other in the content of one item, or outside the items: each element, and each
    /// primitive with extensions, counts; items and answers do not.
    ///
    /// With items nested no deeper than ``GroveQuestionnaire/Questionnaire/maximumItemNesting``, the innermost answer of a
    /// response lies at coding-path component 48 and each element adds at most two (a property and an index), so every
    /// element is within the 64 components FHIRModels reads. A debug build of FHIRModels' encoder overflowed a 544 KB thread
    /// at 21 nested extensions; the deepest resource this allows encodes on one.
    static let maximumDepth = 8

    /// The first element of `resource` beyond ``maximumDepth``, or `nil` if there is none. The walk is iterative and depth
    /// first, and stops at the first element beyond the limit, so a value beyond it is not walked further.
    static func firstTooDeep(in resource: any ModelsR4.Resource) -> TooDeep? {
        var pending = [Pending(value: resource, elements: 0, linkId: nil)]
        while let next = pending.popLast() {
            let value = next.value
            // A primitive's value holds no element, and neither does a primitive without extensions, which most values are.
            if value is any FHIRPrimitiveType || value is String || value is Bool || value is Int {
                continue
            }
            let primitive = value as? any FHIRPrimitiveProtocol
            if let primitive, primitive.extension?.isEmpty ?? true {
                continue
            }
            // A dynamic cast reads through an optional, so the optional passes its value on without being counted itself.
            let mirror = Mirror(reflecting: value)
            if mirror.displayStyle == .optional {
                pending += mirror.children.map { Pending(value: $0.value, elements: next.elements, linkId: next.linkId) }
                continue
            }
            var linkId = next.linkId
            var elements = next.elements
            if let item = value as? QuestionnaireResponseItem {
                (linkId, elements) = (item.linkId.value?.string, 0)
            } else if let item = value as? QuestionnaireItem {
                (linkId, elements) = (item.linkId.value?.string, 0)
            } else if value is QuestionnaireResponseItemAnswer {
                elements = 0
            } else if primitive != nil || value is any ElementReadOnly {
                elements += 1
                guard elements <= maximumDepth else {
                    return TooDeep(linkId: linkId)
                }
            }
            var current: Mirror? = mirror
            while let reflected = current {
                pending += reflected.children.map { Pending(value: $0.value, elements: elements, linkId: linkId) }
                current = reflected.superclassMirror
            }
        }
        return nil
    }

    /// Whether `questionnaire` has a task of a custom kind, whose own code writes its answers or its item's extensions;
    /// Grove's own writer nests only a few elements.
    static func hasCustomKinds(_ questionnaire: GroveQuestionnaire.Questionnaire) -> Bool {
        questionnaire.allTasks.contains { task in
            if case .custom = task.kind.variant { true } else { false }
        }
    }

    /// Whether `responses` hold a custom value, which writes its own answers, on a question of any kind.
    static func holdCustomValues(_ responses: QuestionnaireResponses.Responses) -> Bool {
        responses.contains { _, response in
            if case .custom = response.value {
                return true
            }
            return response.nestedResponses.values.contains { holdCustomValues($0) }
        }
    }

    /// The refusal of an element beyond ``maximumDepth``, naming its item, or `outsideItems`.
    static func refusal(_ tooDeep: TooDeep, outsideItems: String) -> String {
        "The elements of \(tooDeep.linkId.map { "item '\($0)'" } ?? outsideItems) nest more than \(maximumDepth) elements within "
            + "each other"
    }

    /// Whether `items` nest deeper than `levels` levels, the first level being 1, counting items beneath items and beneath
    /// answers. The walk goes into one item at a time and stops at the first item beyond the limit, so a response far beyond
    /// it is not listed; it calls itself once for each level, at most `levels + 1` deep.
    static func nest(_ items: [QuestionnaireResponseItem], deeperThan levels: Int, level: Int = 1) -> Bool {
        for item in items {
            guard level <= levels else {
                return true
            }
            if nest(item.item ?? [], deeperThan: levels, level: level + 1) {
                return true
            }
            for answer in item.answer ?? [] where nest(answer.item ?? [], deeperThan: levels, level: level + 1) {
                return true
            }
        }
        return false
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension ModelsR4.QuestionnaireResponse {
    /// Refuses a response with elements nested deeper than ``FHIRElementNesting/maximumDepth``: custom code and the caller
    /// write elements as they choose, through a custom kind, a custom value on a question of any kind, or the subject,
    /// author, source and identifier.
    func refuseElementsFHIRModelsCannotRead(of responses: GroveQuestionnaire.QuestionnaireResponses, hasCallerElements: Bool) throws {
        guard hasCallerElements
            || FHIRElementNesting.hasCustomKinds(responses.questionnaire)
            || FHIRElementNesting.holdCustomValues(responses.responses) else {
            return
        }
        if let tooDeep = FHIRElementNesting.firstTooDeep(in: self) {
            throw FHIRResponseConversionError(FHIRElementNesting.refusal(tooDeep, outsideItems: "the response outside its items"))
        }
    }
}
