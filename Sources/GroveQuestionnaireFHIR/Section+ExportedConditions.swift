//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveQuestionnaire


@available(iOS 18, macOS 15, watchOS 11, *)
extension GroveQuestionnaire.Questionnaire.Section {
    private typealias Condition = GroveQuestionnaire.Questionnaire.Condition

    /// The conditions that all have to hold for `condition` to hold.
    private static func conjuncts(of condition: Condition) -> Set<Condition> {
        if case .all(let conditions) = condition.simplified() {
            return conditions
        }
        return [condition.simplified()]
    }

    /// Whether an item can state the condition: as an expression, or as comparisons that one `enableBehavior` combines.
    private static func isExportable(_ condition: Condition) -> Bool {
        switch condition.simplified() {
        case .all(let conditions), .any(let conditions):
            conditions.allSatisfy(isComparison)
        case .expression:
            true
        case let condition:
            isComparison(condition)
        }
    }

    private static func isComparison(_ condition: Condition) -> Bool {
        switch condition {
        case .hasResponse, .not(.hasResponse), .responseValueComparison: true
        default: false
        }
    }

    /// The section with the conditions its FHIR items state, and the condition of its FHIR group.
    ///
    /// A task's condition contains those of the section and of the question it is nested beneath. Together they can combine
    /// `all` and `any`, which one `enableWhen` cannot state. Such a task keeps only what its enclosing items do not state
    /// already: FHIR enables an item only while they are enabled, and asks a nested question only once its parent has an answer.
    /// A section whose conditions FHIR can state as they are is returned unchanged, and so is a condition that cannot be
    /// divided safely, which the export then refuses.
    func withExportableConditions() -> (section: Self, groupCondition: GroveQuestionnaire.Questionnaire.Condition) {
        guard tasks.contains(where: { !Self.isExportable($0.enabledCondition) }) else {
            return (self, .none)
        }
        let conditions = Dictionary(tasks.map { ($0.id, Self.conjuncts(of: $0.enabledCondition)) }) { first, _ in first }
        // An expression can refer to the item that states it, and a task does not tell whether that was an enclosing item.
        guard !conditions.values.contains(where: { $0.contains { if case .expression = $0 { true } else { false } } }) else {
            return (self, .none)
        }
        let groupDepths = Dictionary(tasks.map { ($0.id, $0.groupPath.count) }) { first, _ in first }
        var section = self
        for index in tasks.indices where !Self.isExportable(tasks[index].enabledCondition) {
            guard let parent = tasks[index].parentTaskId, let inherited = conditions[parent] else {
                continue
            }
            var own = Self.conjuncts(of: tasks[index].enabledCondition).subtracting(inherited)
            // A display directly beneath its question is shown also before an answer.
            let isInGroup = tasks[index].groupPath.count > (groupDepths[parent] ?? 0)
            if case .instructional = tasks[index].kind.variant, !isInGroup {} else {
                own.remove(.hasResponse(taskId: parent))
            }
            section.tasks[index].enabledCondition = .all(own)
        }
        let topLevel = section.tasks.indices.filter { section.tasks[$0].parentTaskId.flatMap { conditions[$0] } == nil }
        guard fhirGroupId != nil, topLevel.contains(where: { !Self.isExportable(section.tasks[$0].enabledCondition) }) else {
            return (section, .none)
        }
        // The section's own condition is part of every one of these.
        let own = topLevel.map { Self.conjuncts(of: section.tasks[$0].enabledCondition) }
        let common = own.dropFirst().reduce(own.first ?? []) { $0.intersection($1) }
        let comparisons = common.filter(Self.isComparison)
        let candidates = [comparisons] + common.subtracting(comparisons).map { [$0] }
        for group in candidates where Self.isExportable(.all(group)) {
            let remaining = own.map { Condition.all($0.subtracting(group)) }
            guard remaining.allSatisfy(Self.isExportable) else {
                continue
            }
            for (index, condition) in zip(topLevel, remaining) {
                section.tasks[index].enabledCondition = condition
            }
            return (section, .all(group))
        }
        return (section, .none)
    }
}
