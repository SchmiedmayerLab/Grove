//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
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

    /// The components of a path, from the first.
    func components(of path: Int) -> [String] {
        var result: [String] = []
        var current: Int? = path
        while let index = current {
            result.append(components[index])
            current = parents[index]
        }
        return result.reversed()
    }

    /// The components of a path, from the first; each one is a step.
    func components(of path: Int, budget: inout EnablementBudget) throws(EnablementLimit) -> [String] {
        var result: [String] = []
        var current: Int? = path
        while let index = current {
            try budget.spend()
            result.append(components[index])
            current = parents[index]
        }
        return result.reversed()
    }

    func text(of path: Int) -> String {
        components(of: path).joined()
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

    let layout: PairLayout
    private(set) var paths = PairPaths()
    private(set) var records: [Record] = []
    private(set) var problems: [Problem] = []

    init(layout: PairLayout) {
        self.layout = layout
    }

    /// Whether `value` is a valid FHIR value of the type `key` names, as far as enableWhen reads it.
    private static func isValid(_ value: Any, key: String) -> Bool {
        switch key {
        case "valueAttachment":
            return value is FHIRJSONObject
        case "valueInteger":
            return EnablementValue(key: key, value: value) != nil && PairRules.integer(value).flatMap { Int32(exactly: $0) } != nil
        default:
            return EnablementValue(key: key, value: value) != nil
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
            guard let item = (entry.response["linkId"] as? String).flatMap({ layout.item($0, beneath: container.item) }) else {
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
                guard let value = try countedValue(of: answer, at: path, item: item, isFirst: values.isEmpty, budget: &budget) else {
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
    private mutating func countedValue(
        of answer: FHIRJSONObject,
        at path: Int,
        item: Int,
        isFirst: Bool,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementValue? {
        let keys = layout.items[item].answerKeys
        let values = answer.filter { $0.key.hasPrefix("value") }
        guard !keys.isEmpty else {
            try report(.notAnswerable, at: path, budget: &budget)
            return nil
        }
        guard values.count == 1, let value = values.first else {
            try report(.valueCount, at: path, budget: &budget)
            return nil
        }
        guard keys.contains(value.key) else {
            try report(.answerType, at: paths.add(".\(value.key)", after: path), budget: &budget)
            return nil
        }
        guard layout.items[item].repeats || isFirst else {
            try report(.answerRepeated, at: path, budget: &budget)
            return nil
        }
        guard Self.isValid(value.value, key: value.key), let comparable = EnablementValue(key: value.key, value: value.value) else {
            try report(.valueInvalid, at: paths.add(".\(value.key)", after: path), budget: &budget)
            return .other
        }
        return comparable
    }

    mutating func close(_ item: Int, in level: [Int: [Entry]], budget: inout EnablementBudget) throws(EnablementLimit) {
        for duplicate in (level[layout.items[item].first] ?? []).dropFirst(countedEntries(of: item, in: level)) {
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
