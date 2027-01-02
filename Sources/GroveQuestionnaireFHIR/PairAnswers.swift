//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import GroveQuestionnaire


/// How the items of a Questionnaire are found in a response.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PairLayout: Sendable {
    struct Item: Sendable {
        let linkID: String?
        let type: String
        let repeats: Bool
        /// The `value[x]` members an answer can have; empty for an item without answers.
        let answerKeys: Set<String>
        /// The first item with this linkId in the same place.
        var first: Int
    }

    private(set) var items: [Item]
    /// The first item with each linkId directly beneath each item, and at last those without an enclosing item.
    private var byLinkID: [[ExactText: Int]]

    init(_ rules: PairEnableWhenRules) {
        items = []
        byLinkID = Array(repeating: [:], count: rules.items.count + 1)
        for (index, item) in rules.items.enumerated() {
            var first = index
            if let linkID = item.linkID.map(ExactText.init) {
                first = byLinkID[item.parent ?? rules.items.count][linkID] ?? index
                byLinkID[item.parent ?? rules.items.count][linkID] = first
            }
            items.append(Item(
                linkID: item.linkID,
                type: item.type,
                repeats: item.repeats,
                answerKeys: item.answerKeys,
                first: first
            ))
        }
    }

    func item(_ linkID: String, beneath parent: Int?) -> Int? {
        byLinkID[parent ?? items.count][ExactText(linkID)]
    }
}


/// Paths into a response, kept as their last components until a result reports one.
struct PairPaths {
    private var components: [String] = []
    private var parents: [Int?] = []

    /// Names the path of `component` after the path `parent`.
    mutating func add(_ component: String, after parent: Int?) -> Int {
        components.append(component)
        parents.append(parent)
        return components.count - 1
    }

    /// The components of a path, from the first; each one is a step, and so is each 64 bytes of its text.
    func components(of path: Int, budget: inout EnablementBudget) throws(EnablementLimit) -> [String] {
        var result: [String] = []
        var current: Int? = path
        while let index = current {
            try budget.spend(steps: 1 + components[index].utf8.count / 64)
            result.append(components[index])
            current = parents[index]
        }
        return result.reversed()
    }
}


/// The items of a response, as an ``EnablementPlacement`` reads them.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PairAnswers: EnablementAnswers {
    struct Container {
        /// The enclosing item.
        let item: Int?
        let responses: [Any]
        /// The path of the `item` list; `nil` where the response omits it.
        let path: Int?
    }

    struct Entry {
        let response: FHIRJSONObject
        let path: Int
    }

    /// What the response holds of an occurrence.
    struct Record {
        let path: Int?
        /// The positions of the answers that count.
        let answers: [Int]
    }

    struct Problem {
        let path: Int
        let kind: QuestionnaireEnablement.AnswerProblem.Kind
    }

    /// A stored answer: the path of its item in the response, and its position.
    private struct AnswerKey: Hashable {
        let entry: Int
        let position: Int
    }

    let layout: PairLayout
    private(set) var paths = PairPaths()
    private(set) var records: [Record] = []
    private(set) var problems: [Problem] = []
    /// The stored answers translated so far, since each definition of a duplicated linkId reads them again; `nil` for a
    /// value that is not valid FHIR.
    private var translated: [AnswerKey: EnablementValue?] = [:]

    init(layout: PairLayout) {
        self.layout = layout
    }

    /// The value `value` states if it is a valid FHIR value of the type `key` names, as far as enableWhen reads it.
    private static func translate(_ value: Any, key: String) -> EnablementValue? {
        switch key {
        case "valueAttachment" where !(value is FHIRJSONObject):
            return nil
        case "valueInteger":
            guard let integer = PairRules.integer(value), Int32(exactly: integer) != nil else {
                return nil
            }
            return EnablementValue(key: key, value: value)
        default:
            return EnablementValue(key: key, value: value)
        }
    }

    /// The container of the response's `item` list.
    mutating func root(_ responses: [Any]) -> Container {
        Container(item: nil, responses: responses, path: paths.add("QuestionnaireResponse.item", after: nil))
    }

    mutating func open(
        _ container: Container,
        for items: [Int],
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> [Int: [Entry]] {
        try budget.spend(steps: container.responses.count)
        var entries: [Int: [Entry]] = [:]
        for (index, element) in container.responses.enumerated() {
            let entry = Entry(response: element as? FHIRJSONObject ?? [:], path: paths.add("[\(index)]", after: container.path))
            let linkID = entry.response["linkId"] as? String
            // Looking up the linkId reads it, a step for each 64 bytes, since each definition of a duplicated group opens
            // the same items again.
            try budget.spend(steps: (linkID?.utf8.count ?? 0) / 64)
            guard let item = linkID.flatMap({ layout.item($0, beneath: container.item) }) else {
                try report(.itemUnknown, at: entry.path, budget: &budget)
                continue
            }
            entries[item, default: []].append(entry)
        }
        return entries
    }

    func instanceCount(of item: Int, in level: [Int: [Entry]]) -> Int {
        guard layout.items[item].linkID != nil else {
            return 0
        }
        return max(1, countedEntries(of: item, in: level))
    }

    /// Only a repeating group has several instances in one container; of a duplicated item, the first counts.
    private func countedEntries(of item: Int, in level: [Int: [Entry]]) -> Int {
        let count = level[layout.items[item].first]?.count ?? 0
        return layout.items[item].type == "group" && layout.items[item].repeats ? count : min(1, count)
    }

    mutating func instance(
        _ position: Int,
        of item: Int,
        in level: [Int: [Entry]],
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementInstance<Container> {
        let entries = level[layout.items[item].first] ?? []
        let entry = position < entries.count ? entries[position] : nil
        let answers = entry?.response["answer"] as? [Any] ?? []
        guard layout.items[item].type != "group" else {
            if let entry, !answers.isEmpty {
                try report(.answerOnGroup, at: paths.add(".answer[0]", after: entry.path), budget: &budget)
            }
            records.append(Record(path: entry?.path, answers: []))
            let responses = entry?.response["item"] as? [Any] ?? []
            let container = Container(item: item, responses: responses, path: entry.map { paths.add(".item", after: $0.path) })
            return .init(values: [], isAnswered: false, slots: [.init(answerIndex: nil, container: container)])
        }
        var values: [EnablementValue] = []
        var positions: [Int] = []
        var slots: [EnablementInstance<Container>.Slot] = []
        if let entry {
            if (entry.response["item"] as? [Any])?.isEmpty == false {
                try report(.itemsOutsideAnswer, at: paths.add(".item[0]", after: entry.path), budget: &budget)
            }
            try budget.spend(steps: answers.count)
            for (position, element) in answers.enumerated() {
                let path = paths.add(".answer[\(position)]", after: entry.path)
                let answer = element as? FHIRJSONObject ?? [:]
                let key = AnswerKey(entry: entry.path, position: position)
                guard let value = try countedValue(of: answer, at: path, key: key, item: item, isFirst: values.isEmpty, budget: &budget) else {
                    try reportItems(beneath: answer, at: path, budget: &budget)
                    continue
                }
                let container = Container(item: item, responses: answer["item"] as? [Any] ?? [], path: paths.add(".item", after: path))
                slots.append(.init(answerIndex: values.count, container: container))
                values.append(value)
                positions.append(position)
            }
        }
        if slots.isEmpty {
            slots = [.init(answerIndex: 0, container: Container(item: item, responses: [], path: nil))]
        }
        records.append(Record(path: entry?.path, answers: positions))
        return .init(values: values, isAnswered: !answers.isEmpty, slots: slots)
    }

    /// The value of an answer that counts; otherwise reports why it does not.
    ///
    /// An answer counts when it states one value of a type the item's answers have; of a question that does not
    /// repeat, only the first does. A value that is not valid FHIR still counts, as one no condition can compare:
    /// dropping it would make `!=` behave like an unanswered item.
    private mutating func countedValue( // swiftlint:disable:this function_parameter_count
        of answer: FHIRJSONObject,
        at path: Int,
        key answerKey: AnswerKey,
        item: Int,
        isFirst: Bool,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementValue? {
        let keys = layout.items[item].answerKeys
        // Reading the answer's members is a step each, since each definition of a duplicated linkId reads them again.
        try budget.spend(steps: answer.count)
        var value: (key: String, value: Any)?
        var valueCount = 0
        for member in answer where member.key.hasPrefix("value") {
            valueCount += 1
            value = member
        }
        guard !keys.isEmpty else {
            try report(.notAnswerable, at: path, budget: &budget)
            return nil
        }
        guard valueCount == 1, let value else {
            try report(.valueCount, at: path, budget: &budget)
            return nil
        }
        // Looking up the member's name and writing it into a path reads it, a step for each 64 bytes.
        try budget.spend(steps: value.key.utf8.count / 64)
        guard keys.contains(value.key) else {
            try report(.answerType, at: paths.add(".\(value.key)", after: path), budget: &budget)
            return nil
        }
        guard layout.items[item].repeats || isFirst else {
            try report(.answerRepeated, at: path, budget: &budget)
            return nil
        }
        let comparable: EnablementValue?
        if let known = translated[answerKey] {
            comparable = known
        } else {
            // Translating a date or time parses its text, a step for each 64 bytes.
            try budget.spend(steps: ((value.value as? String)?.utf8.count ?? 0) / 64)
            comparable = Self.translate(value.value, key: value.key)
            translated[answerKey] = .some(comparable)
        }
        guard let comparable else {
            try report(.valueInvalid, at: paths.add(".\(value.key)", after: path), budget: &budget)
            return .other
        }
        return comparable
    }

    mutating func close(_ item: Int, in level: [Int: [Entry]], budget: inout EnablementBudget) throws(EnablementLimit) {
        for duplicate in (level[layout.items[item].first] ?? []).dropFirst(countedEntries(of: item, in: level)) {
            // Visiting the duplicate is a step, and so is reporting it.
            try budget.spend()
            try report(layout.items[item].type == "group" ? .instanceRepeated : .itemDuplicate, at: duplicate.path, budget: &budget)
            let answers = duplicate.response["answer"] as? [Any] ?? []
            try budget.spend(steps: answers.count)
            for (position, answer) in answers.enumerated() {
                try reportItems(
                    beneath: answer as? FHIRJSONObject ?? [:],
                    at: paths.add(".answer[\(position)]", after: duplicate.path),
                    budget: &budget
                )
            }
        }
    }

    private mutating func report(
        _ kind: QuestionnaireEnablement.AnswerProblem.Kind,
        at path: Int,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) {
        try budget.spend()
        problems.append(Problem(path: path, kind: kind))
    }

    /// Reports the items beneath an answer that does not count, which are not evaluated.
    private mutating func reportItems(
        beneath answer: FHIRJSONObject,
        at path: Int,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) {
        if (answer["item"] as? [Any])?.isEmpty == false {
            try report(.itemsNotEvaluated, at: paths.add(".item[0]", after: path), budget: &budget)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairRules {
    /// The Foundation value of parsed answers, as the evaluation reads them. Each value is a step, and so is each member
    /// or element, spent before the room for them is taken, and each 64 bytes of a member's name or a number's digits,
    /// which are hashed or parsed; the nesting is bounded by the parser.
    static func foundationValue(
        _ value: LosslessJSONValue,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> Any {
        try budget.spend()
        switch value {
        case let .object(members):
            try budget.spend(steps: members.count)
            // With room for every member, no name is hashed again as the object grows.
            var object = [String: Any](minimumCapacity: members.count)
            for (name, member) in members {
                try budget.spend(steps: name.utf8.count / 64)
                object[name] = try foundationValue(member, budget: &budget)
            }
            return object
        case let .array(elements):
            try budget.spend(steps: elements.count)
            var array: [Any] = []
            array.reserveCapacity(elements.count)
            for element in elements {
                try array.append(foundationValue(element, budget: &budget))
            }
            return array
        case let .number(digits):
            try budget.spend(steps: digits.utf8.count / 64)
            return foundationValue(value)
        case .string, .boolean, .null:
            return foundationValue(value)
        }
    }
}
