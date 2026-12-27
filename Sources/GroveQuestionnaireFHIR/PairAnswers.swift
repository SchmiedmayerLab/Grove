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
                answerKeys: PairRules.answerTypes(of: item.definition),
                first: first
            ))
        }
    }

    func item(_ linkID: String, beneath parent: Int?) -> Int? {
        byLinkID[parent ?? items.count][ExactText(linkID)]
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
        let path: String?
    }

    struct Entry {
        let response: FHIRJSONObject
        let path: String
    }

    /// What the response holds of an occurrence.
    struct Record {
        let path: String?
        /// The positions of the answers that count.
        let answers: [Int]
    }

    let layout: PairLayout
    private(set) var records: [Record] = []
    private(set) var problems: [QuestionnaireEnablement.AnswerProblem] = []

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

    mutating func open(
        _ container: Container,
        for items: [Int],
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> [Int: [Entry]] {
        try budget.spend(steps: container.responses.count)
        var entries: [Int: [Entry]] = [:]
        for (index, element) in container.responses.enumerated() {
            let entry = Entry(response: element as? FHIRJSONObject ?? [:], path: "\(container.path ?? "")[\(index)]")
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
                try report(.answerOnGroup, at: "\(entry.path).answer[0]", budget: &budget)
            }
            records.append(Record(path: entry?.path, answers: []))
            let responses = entry?.response["item"] as? [Any] ?? []
            let container = Container(item: item, responses: responses, path: entry.map { "\($0.path).item" })
            return .init(values: [], isAnswered: false, slots: [.init(answerIndex: nil, container: container)])
        }
        var values: [EnablementValue] = []
        var positions: [Int] = []
        var slots: [EnablementInstance<Container>.Slot] = []
        if let entry {
            if (entry.response["item"] as? [Any])?.isEmpty == false {
                try report(.itemsOutsideAnswer, at: "\(entry.path).item[0]", budget: &budget)
            }
            try budget.spend(steps: answers.count)
            for (position, element) in answers.enumerated() {
                let path = "\(entry.path).answer[\(position)]"
                let answer = element as? FHIRJSONObject ?? [:]
                guard let value = try countedValue(of: answer, at: path, item: item, isFirst: values.isEmpty, budget: &budget) else {
                    try reportItems(beneath: answer, at: path, budget: &budget)
                    continue
                }
                let container = Container(item: item, responses: answer["item"] as? [Any] ?? [], path: "\(path).item")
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
        at path: String,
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
            try report(.answerType, at: "\(path).\(value.key)", budget: &budget)
            return nil
        }
        guard layout.items[item].repeats || isFirst else {
            try report(.answerRepeated, at: path, budget: &budget)
            return nil
        }
        guard Self.isValid(value.value, key: value.key), let comparable = EnablementValue(key: value.key, value: value.value) else {
            try report(.valueInvalid, at: "\(path).\(value.key)", budget: &budget)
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
                try reportItems(beneath: answer as? FHIRJSONObject ?? [:], at: "\(duplicate.path).answer[\(position)]", budget: &budget)
            }
        }
    }

    private mutating func report(
        _ kind: QuestionnaireEnablement.AnswerProblem.Kind,
        at path: String,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) {
        try budget.spend()
        problems.append(.init(path: path, kind: kind))
    }

    /// Reports the items beneath an answer that does not count, which are not evaluated.
    private mutating func reportItems(
        beneath answer: FHIRJSONObject,
        at path: String,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) {
        if (answer["item"] as? [Any])?.isEmpty == false {
            try report(.itemsNotEvaluated, at: "\(path).item[0]", budget: &budget)
        }
    }
}
