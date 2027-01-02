//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


/// The answers of a form, read in document order for the placement of its items.
///
/// A form holds one instance of each item. A question has a slot for each answer, or one without any; the follow-up tasks of
/// a selected option are stored in its container, and the tasks nested beneath a question are stored next to it, beneath
/// its first answer. A custom kind has a slot for each container it stores.
@available(iOS 18, macOS 15, watchOS 11, *)
struct FormAnswers: EnablementAnswers {
    /// A container of the answers, with what it holds, so that reading it does not walk its path again.
    struct Stored {
        let path: QuestionnaireResponses.ResponsesPath
        let answers: QuestionnaireResponses.Responses
        /// The length of the path: the bytes of its ids, and 16 for each component.
        let bytes: Int

        init(path: QuestionnaireResponses.ResponsesPath, answers: QuestionnaireResponses.Responses, bytes: Int) {
            self.path = path
            self.answers = answers
            self.bytes = bytes
        }

        /// A container that holds nothing yet; reading its path is a step for each 64 of its components.
        init(empty path: QuestionnaireResponses.ResponsesPath, budget: inout EnablementBudget) throws(EnablementLimit) {
            try budget.spend(steps: 1 + path.count / 64)
            self.path = path
            answers = .init()
            bytes = path.reduce(0) { bytes, component in
                switch component {
                case .task(let id), .choiceOption(let id): bytes + id.utf8.count + 16
                }
            }
        }
    }

    struct Container {
        /// Where the follow-up tasks of the slot's option are stored.
        var followUps: Stored?
        /// Where the other items are stored.
        var flat: Stored?
        /// Where the expressions of the items without storage are evaluated.
        var scope: QuestionnaireResponses.ResponsesPath
    }

    /// A stored task, hashed once when it is made, where its placement charges the hashing, so that growing a dictionary
    /// of keys does not read their text again.
    struct Key: Hashable {
        let path: QuestionnaireResponses.ResponsesPath
        let taskId: Questionnaire.Task.ID
        private let hash: Int

        init(path: QuestionnaireResponses.ResponsesPath, taskId: Questionnaire.Task.ID) {
            self.path = path
            self.taskId = taskId
            var hasher = Hasher()
            hasher.combine(path)
            hasher.combine(taskId)
            hash = hasher.finalize()
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.hash == rhs.hash && lhs.taskId == rhs.taskId && lhs.path == rhs.path
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(hash)
        }
    }

    let form: FormEnablementRules
    /// Where each occurrence is stored, if it is.
    private(set) var storage: [QuestionnaireResponses.ResponsesPath?] = []
    /// Where the expressions of each occurrence are evaluated.
    private(set) var scopes: [QuestionnaireResponses.ResponsesPath] = []
    /// The occurrence of each stored task.
    private(set) var lookup: [Key: Int] = [:]
    /// The response of each stored occurrence of a custom kind, which compares its own answers.
    private(set) var customResponses: [Int: QuestionnaireResponses.Response.Value] = [:]
    /// The stored occurrences of date and time questions whose stored date or time is no value FHIR can write, in document
    /// order; a custom value writes itself.
    private(set) var unwritable: [Int] = []

    init(form: FormEnablementRules) {
        self.form = form
    }

    /// The answers read for a finished placement, to read more occurrences after its own; copying where its occurrences are
    /// stored and evaluated is a step for each 64 entries.
    init(continuing base: Self, budget: inout EnablementBudget) throws(EnablementLimit) {
        try budget.spend(steps: 1 + (base.storage.count + base.customResponses.count) / 32)
        form = base.form
        storage = base.storage
        scopes = base.scopes
        customResponses = base.customResponses
    }

    /// The steps to read `count` answers or containers and put them in order: one for each, and one more for each doubling.
    private static func steps(reading count: Int) -> Int {
        (count + 1) * (Int.bitWidth - count.leadingZeroBitCount + 1)
    }

    func open(_ container: Container, for items: [Int], budget: inout EnablementBudget) -> Container {
        container
    }

    func instanceCount(of item: Int, in level: Container) -> Int {
        1
    }

    mutating func instance(
        _ position: Int,
        of item: Int,
        in level: Container,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> EnablementInstance<Container> {
        let stored = form.isFollowUp[item] ? level.followUps : level.flat
        storage.append(stored?.path)
        scopes.append(stored?.path ?? level.scope)
        guard case .task(let task) = form.items[item] else {
            return EnablementInstance(values: [], isAnswered: true, slots: [.init(answerIndex: nil, container: level)])
        }
        guard let stored else {
            let empty = Container(followUps: nil, flat: nil, scope: level.scope)
            return EnablementInstance(values: [], isAnswered: false, slots: [.init(answerIndex: nil, container: empty)])
        }
        // The key is hashed with its path.
        try budget.spend(steps: 1 + (stored.bytes + task.id.utf8.count) / 64)
        lookup[Key(path: stored.path, taskId: task.id)] = storage.count - 1
        let response = stored.answers[task.id]
        if case .custom = task.kind.variant {
            customResponses[storage.count - 1] = response.value
        }
        let (selected, options) = try read(response, of: task, item: item, budget: &budget)
        let values = EnablementValue.answers(of: response.value, for: task, selected: selected, units: form.units[item] ?? [:])
        if case .dateTime = task.kind.variant, case .date = response.value, values.contains(where: { if case .other = $0 { true } else { false } }) {
            unwritable.append(storage.count - 1)
        }
        let isAnswered = if case .instructional = task.kind.variant { true } else { response.value != .none }
        var containers: [Questionnaire.Task.Kind.ChoiceConfig.Option.ID?] = options
        if case .custom = task.kind.variant {
            // Without a stored container, the items stored next to the task get a slot of their own.
            if containers.isEmpty {
                containers.insert(nil, at: 0)
            }
        } else {
            containers += Array(repeating: nil, count: max(values.count, 1) - min(containers.count, max(values.count, 1)))
        }
        var slots: [EnablementInstance<Container>.Slot] = []
        for (index, id) in containers.enumerated() {
            var followUps: Stored?
            if let id {
                // Writing the path of the container is paid for by its length.
                let bytes = stored.bytes + task.id.utf8.count + id.utf8.count + 32
                try budget.spend(steps: 1 + bytes / 64)
                followUps = Stored(
                    path: stored.path.appending(taskId: task.id).appending(choiceOption: id),
                    answers: Self.container(id, of: response),
                    bytes: bytes
                )
            }
            slots.append(.init(
                answerIndex: index < values.count ? index : nil,
                container: Container(followUps: followUps, flat: index == 0 ? stored : nil, scope: followUps?.path ?? stored.path)
            ))
        }
        return EnablementInstance(values: values, isAnswered: isAnswered, slots: slots)
    }

    func close(_ item: Int, in level: Container, budget: inout EnablementBudget) {}

    /// The values of the selected options of a choice, in the order of the options, and the follow-up containers of the task
    /// in the order of its answers: a choice has one for each selected option, and its free text and an unreadable token
    /// have none, so their follow-up items occur without answers; a custom kind has the containers it stores, by their
    /// ids. What the response holds is paid for before it is read, and the options are read through their compiled
    /// positions.
    private func read(
        _ response: QuestionnaireResponses.Response,
        of task: Questionnaire.Task,
        item: Int,
        budget: inout EnablementBudget
    ) throws(EnablementLimit) -> (selected: [EnablementValue], containers: [Questionnaire.Task.Kind.ChoiceConfig.Option.ID]) {
        switch task.kind.variant {
        case .choice(let config):
            let choice = response.value.choiceValue
            // The count is paid for before the tokens are visited; then each token is hashed and looked up as an id and
            // as a code, each 64 bytes of it a step.
            try budget.spend(steps: Self.steps(reading: choice.selectedOptions.count))
            try budget.spend(steps: choice.selectedOptions.reduce(0) { $0 + $1.utf8.count / 64 })
            guard let options = form.choices[item] else {
                return ([], [])
            }
            let selection = options.selection(of: choice.selectedOptions)
            // The free-text answer comes last and has no container, so its follow-up items occur without answers.
            let containers = !form.hasFollowUps.contains(item) ? [] : selection.positions.map { config.options[$0].id }
            return (selection.values, containers)
        case .custom:
            try budget.spend(steps: Self.steps(reading: response.nestedResponses.count))
            guard form.hasFollowUps.contains(item) else {
                return ([], [])
            }
            let ids = response.nestedResponses.keys.map { identifier in
                switch identifier {
                case .choiceOption(let optionId): optionId
                }
            }
            // Putting the ids in order compares their text: each id takes part in as many comparisons as reading the
            // containers is charged for, each 64 bytes of it a step.
            let textSteps = ids.reduce(0) { $0 + $1.utf8.count / 64 }
            try budget.spend(steps: textSteps * (Int.bitWidth - ids.count.leadingZeroBitCount + 1))
            return ([], ids.sorted())
        case .fileAttachment:
            try budget.spend(steps: (response.value.attachmentsValue?.count ?? 0) + 1)
            return ([], [])
        case .numeric:
            // A unit is looked up by its code.
            try budget.spend(steps: 1 + (response.value.quantityValue?.unitCode.utf8.count ?? 0) / 64)
            return ([], [])
        case .dateTime:
            // The digits of the fraction are checked, a step for each 64 bytes.
            let fraction = if case let .date(_, secondFraction) = response.value { secondFraction.utf8.count } else { 0 }
            try budget.spend(steps: 1 + fraction / 64)
            return ([], [])
        case .instructional, .boolean, .freeText:
            try budget.spend()
            return ([], [])
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FormAnswers {
    /// The follow-up answers stored under exactly `id`: the responses find a key by canonical equivalence, so a container
    /// under a key written otherwise, such as an option's code, belongs to no option, as cleanup and the export treat it.
    fileprivate static func container(_ id: String, of response: QuestionnaireResponses.Response) -> QuestionnaireResponses.Responses {
        let key = QuestionnaireResponses.Response.NestedResponseIdentifier.choiceOption(id)
        guard let index = response.nestedResponses.index(forKey: key),
              case .choiceOption(let stored) = response.nestedResponses[index].key,
              stored.utf8.elementsEqual(id.utf8) else {
            return .init()
        }
        return response.nestedResponses[index].value
    }
}
