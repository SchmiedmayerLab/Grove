//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// The limit an evaluation exceeds. Nothing is known about the enablement of the items then.
package enum EnablementLimit: Error {
    case occurrences
    case steps
    case conditionResults
}


/// The work an evaluation may still do.
///
/// A step is one visit: of an answer, a condition, a dependency, a candidate in the search for a question, or one comparison.
package struct EnablementBudget: Sendable {
    /// A form a participant fills in stays far below it. A small response to a large form can exceed it, since an item
    /// occurs once beneath each repetition or answer that encloses it.
    package static let maximumOccurrences = 100_000
    /// The most steps, about half a second of processor time in an optimized build, where a step took at most 1.1 µs;
    /// a realistic form takes a few hundred. In practice it also bounds the occurrences, which cost several steps each.
    package static let maximumSteps = 500_000

    private var occurrences: Int
    private var steps: Int
    private let initialSteps: Int
    private var conditionResults = 100_000

    /// The steps spent so far.
    package var spentSteps: Int {
        initialSteps - steps
    }

    /// The steps still to spend.
    package var remainingSteps: Int {
        steps
    }

    package init(occurrences: Int = Self.maximumOccurrences, steps: Int = Self.maximumSteps) {
        self.occurrences = occurrences
        self.steps = steps
        self.initialSteps = steps
    }

    package mutating func spend(steps count: Int = 1) throws(EnablementLimit) {
        guard steps >= count else {
            throw .steps
        }
        steps -= count
    }

    mutating func spendOccurrence() throws(EnablementLimit) {
        guard occurrences > 0 else {
            throw .occurrences
        }
        occurrences -= 1
    }

    mutating func spend(conditionResults count: Int) throws(EnablementLimit) {
        guard conditionResults >= count else {
            throw .conditionResults
        }
        conditionResults -= count
    }
}


/// One instance of an item among stored answers.
package struct EnablementInstance<Container> {
    /// Where the items beneath the instance are stored: once for a group, and once for each counted answer of a question,
    /// or once for a question without any.
    package struct Slot {
        /// The position of the answer among those that count; `nil` beneath a group.
        package let answerIndex: Int?
        package let container: Container
        /// Whether the answers do not hold the slot, so that its items are candidates only for the items inside it.
        package let isScope: Bool

        package init(answerIndex: Int?, container: Container, isScope: Bool = false) {
            self.answerIndex = answerIndex
            self.container = container
            self.isScope = isScope
        }
    }

    /// The values of the answers that count.
    package let values: [EnablementValue]
    /// Whether a question has an answer, also one that does not count.
    package let isAnswered: Bool
    package let slots: [Slot]

    package init(values: [EnablementValue], isAnswered: Bool, slots: [Slot]) {
        self.values = values
        self.isAnswered = isAnswered
        self.slots = slots
    }
}


/// Stored answers, read one instance at a time in document order.
package protocol EnablementAnswers {
    /// Where the instances of a list of items are stored.
    associatedtype Container
    /// A container that has been read.
    associatedtype Level

    mutating func open(_ container: Container, for items: [Int], budget: inout EnablementBudget) throws(EnablementLimit) -> Level
    /// How many instances of `item` there are at `level`: at least one, also when the answers omit it, unless the item cannot occur.
    func instanceCount(of item: Int, in level: Level) -> Int
    /// The next instance; it becomes the next occurrence.
    mutating func instance(
        _ position: Int,
        of item: Int,
        in level: Level,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementInstance<Container>
    /// Called after the last instance of `item` and everything beneath it.
    mutating func close(_ item: Int, in level: Level, budget: inout EnablementBudget) throws(EnablementLimit)
}


/// Every instance of the items of a form, in document order, also where the answers omit it: once in every instance of
/// an enclosing group, and once beneath every counted answer of an enclosing question, or once if it has none. A
/// condition thereby reads the instance a participant sees.
package struct EnablementPlacement: Sendable {
    package struct Occurrence: Sendable {
        /// The position of the item in ``EnablementRules/items``.
        package let item: Int
        package let parent: Int?
        /// The position of the answer the occurrence lies beneath, among those of the enclosing question that count.
        package let answerIndex: Int?
        /// The position among the instances of the item in one container.
        package let repetition: Int
        let values: [EnablementValue]
        let isAnswered: Bool
        /// The position after the last occurrence beneath this one.
        fileprivate(set) var end: Int
        /// The innermost scope the occurrence lies in, if any.
        fileprivate let scope: Int?
    }

    private enum Frame<Answers: EnablementAnswers> {
        case level(Answers.Level, items: ArraySlice<Int>, in: Place)
        case instances(Range<Int>, of: Int, Answers.Level, in: Place)
        /// The slots of an occurrence still to read, after the scope of the slot read last, if it was one.
        case slots(ArraySlice<EnablementInstance<Answers.Container>.Slot>, of: Int, closing: Int?)
    }

    private struct Place {
        var parent: Int?
        var answerIndex: Int?
        var scope: Int?
    }

    /// Items placed in a container that holds nothing yet, after the occurrences of a finished placement.
    private struct Addition {
        /// The first occurrence beneath the container.
        let start: Int
        /// The occurrence of the finished placement before which the container lies in document order.
        let insertion: Int
        /// The occurrence the container belongs to.
        let owner: Int
        /// How many scopes the finished placement has.
        let scopes: Int
    }

    package private(set) var occurrences: [Occurrence] = []
    /// The occurrences inside each scope.
    private var scopes: [Range<Int>] = []
    /// The occurrences of each item that has any, so that an evaluation allocates nothing for items it never reaches.
    private var byItem: [Int: [Int]] = [:]
    private var addition: Addition?

    /// Reads the answers in `root` and everything beneath them. Items may nest to any depth.
    package init<Answers: EnablementAnswers>(
        rules: EnablementRules,
        answers: inout Answers,
        root: Answers.Container,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) {
        let level = try answers.open(root, for: rules.roots, budget: &budget)
        try place([.level(level, items: rules.roots[...], in: Place())], rules: rules, answers: &answers, budget: &budget)
    }

    /// Adds the items beneath `owner` in `slot`, a container that holds nothing yet, to a finished placement: the slot is a
    /// scope of its own, and it lies before the occurrence `insertion` in document order. Its occurrences follow those of
    /// the finished placement, which stay as they are; a condition inside the slot reads the nearest instance in document
    /// order. Copying the finished placement is a step for each 64 of its occurrences and lists.
    package init<Answers: EnablementAnswers>(
        extending base: EnablementPlacement,
        beneath owner: Int,
        in slot: EnablementInstance<Answers.Container>.Slot,
        before insertion: Int,
        rules: EnablementRules,
        answers: inout Answers,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) {
        try budget.spend(steps: 1 + (base.occurrences.count + base.scopes.count + base.byItem.count) / 64)
        self = base
        addition = Addition(start: base.occurrences.count, insertion: insertion, owner: owner, scopes: base.scopes.count)
        let end = occurrences[owner].end
        try place([.slots([slot][...], of: owner, closing: nil)], rules: rules, answers: &answers, budget: &budget)
        occurrences[owner].end = end
    }

    /// How many of the ascending `indices` are less than `bound`.
    private static func count(of indices: [Int], before bound: Int, budget: inout EnablementBudget) throws(EnablementLimit) -> Int {
        var range = indices.startIndex..<indices.endIndex
        while !range.isEmpty {
            try budget.spend()
            let middle = range.lowerBound + range.count / 2
            range = indices[middle] < bound ? (middle + 1)..<range.upperBound : range.lowerBound..<middle
        }
        return range.lowerBound
    }

    private mutating func place<Answers: EnablementAnswers>(
        _ frames: [Frame<Answers>],
        rules: EnablementRules,
        answers: inout Answers,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) {
        var stack = frames
        while let frame = stack.popLast() {
            switch frame {
            case let .level(level, items, place):
                guard let item = items.first else {
                    continue
                }
                try budget.spend()
                stack.append(.level(level, items: items.dropFirst(), in: place))
                stack.append(.instances(0..<answers.instanceCount(of: item, in: level), of: item, level, in: place))
            case let .instances(positions, item, level, place):
                guard let position = positions.first else {
                    try answers.close(item, in: level, budget: &budget)
                    continue
                }
                try budget.spendOccurrence()
                stack.append(.instances(positions.dropFirst(), of: item, level, in: place))
                let instance = try answers.instance(position, of: item, in: level, budget: &budget)
                byItem[item, default: []].append(occurrences.count)
                stack.append(.slots(instance.slots[...], of: occurrences.count, closing: nil))
                occurrences.append(Occurrence(
                    item: item,
                    parent: place.parent,
                    answerIndex: place.answerIndex,
                    repetition: position,
                    values: instance.values,
                    isAnswered: instance.isAnswered,
                    end: occurrences.count + 1,
                    scope: place.scope
                ))
            case let .slots(slots, occurrence, closing):
                if let closing {
                    scopes[closing] = scopes[closing].lowerBound..<occurrences.count
                }
                guard let slot = slots.first else {
                    occurrences[occurrence].end = occurrences.count
                    continue
                }
                try budget.spend()
                let scope = slot.isScope ? scopes.count : occurrences[occurrence].scope
                if slot.isScope {
                    scopes.append(occurrences.count..<occurrences.count)
                }
                stack.append(.slots(slots.dropFirst(), of: occurrence, closing: slot.isScope ? scope : nil))
                let children = rules.items[occurrences[occurrence].item].children
                let level = try answers.open(slot.container, for: children, budget: &budget)
                stack.append(.level(level, items: children[...], in: Place(parent: occurrence, answerIndex: slot.answerIndex, scope: scope)))
            }
        }
    }

    /// Whether the occurrence `candidate` can be read from `occurrence`: it lies in no scope, or `occurrence` lies in its
    /// scope as well. Each look is a step. An added occurrence lies in a scope of the finished placement if its owner does.
    private func isVisible(_ candidate: Int, from occurrence: Int, budget: inout EnablementBudget) throws(EnablementLimit) -> Bool {
        try budget.spend()
        guard let scope = occurrences[candidate].scope else {
            return true
        }
        if let added = addition, occurrence >= added.start, scope < added.scopes {
            return scopes[scope].contains(added.owner)
        }
        return scopes[scope].contains(occurrence)
    }

    /// The instance of the item `question` that a condition of the occurrence reads.
    ///
    /// Follows FHIR R4 `Questionnaire.item.enableWhen.question`: the nearest occurrence on the ancestor axis,
    /// then on the preceding axis, then on the following axis. A condition never reads its own item, nor an occurrence
    /// inside a scope it is not in.
    func source(of question: Int, from occurrence: Int, budget: inout EnablementBudget) throws(EnablementLimit) -> Int? {
        // Reading the occurrence is a step.
        try budget.spend()
        guard occurrences[occurrence].item != question else {
            return nil
        }
        var ancestor = occurrences[occurrence].parent
        while let index = ancestor {
            try budget.spend()
            if occurrences[index].item == question {
                return index
            }
            ancestor = occurrences[index].parent
        }
        // The occurrences beneath an item directly follow it. Fetching the item's occurrences is a step.
        try budget.spend()
        let candidates = byItem[question] ?? []
        // From an added occurrence, the occurrences of the finished placement from `insertion` on follow it.
        let added = addition.flatMap { occurrence >= $0.start ? $0 : nil }
        var preceding = try Self.count(of: candidates, before: occurrence, budget: &budget)
        while preceding > 0 {
            if let added, candidates[preceding - 1] < added.start, candidates[preceding - 1] >= added.insertion {
                preceding = try Self.count(of: candidates, before: added.insertion, budget: &budget)
                continue
            }
            if try isVisible(candidates[preceding - 1], from: occurrence, budget: &budget) {
                return candidates[preceding - 1]
            }
            preceding -= 1
        }
        var following = try Self.count(of: candidates, before: occurrences[occurrence].end, budget: &budget)
        while following < candidates.count {
            if try isVisible(candidates[following], from: occurrence, budget: &budget) {
                return candidates[following]
            }
            following += 1
        }
        guard let added else {
            return nil
        }
        return try firstVisible(of: candidates, in: added.insertion..<added.start, from: occurrence, budget: &budget)
    }

    /// The first of the candidates among the occurrences `range` that the occurrence can read.
    private func firstVisible(
        of candidates: [Int],
        in range: Range<Int>,
        from occurrence: Int,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> Int? {
        var next = try Self.count(of: candidates, before: range.lowerBound, budget: &budget)
        let end = try Self.count(of: candidates, before: range.upperBound, budget: &budget)
        while next < end {
            if try isVisible(candidates[next], from: occurrence, budget: &budget) {
                return candidates[next]
            }
            next += 1
        }
        return nil
    }
}
