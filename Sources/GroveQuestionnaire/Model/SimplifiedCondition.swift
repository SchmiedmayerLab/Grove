//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation


/// A simplified condition, built once from the innermost conditions outwards.
///
/// ``init(_:)`` simplifies every part too, so the values it creates compare and hash as they are. A `Condition` simplifies itself whenever it is compared
/// or hashed, so simplifying one through sets of conditions would repeat the work at every level. Task ids and expressions
/// compare by their exact characters, as FHIR compares strings.
@available(iOS 18, macOS 15, watchOS 11, *)
indirect enum SimplifiedCondition: Hashable {
    case not(Self)
    case any(Set<Self>)
    case all(Set<Self>)
    case hasResponse(taskId: Questionnaire.Task.ID)
    case isMissingResponse(taskId: Questionnaire.Task.ID)
    case responseValueComparison(
        taskId: Questionnaire.Task.ID,
        operator: Questionnaire.Condition.ComparisonOperator,
        value: Questionnaire.Condition.Value
    )
    case expression(String)

    /// The simplified condition as a `Condition`.
    var condition: Questionnaire.Condition {
        switch self {
        case .not(let inner):
            .not(inner.condition)
        case .any(let conditions):
            .any(Set(conditions.map(\.condition)))
        case .all(let conditions):
            .all(Set(conditions.map(\.condition)))
        case .hasResponse(let taskId):
            .hasResponse(taskId: taskId)
        case .isMissingResponse(let taskId):
            .isMissingResponse(taskId: taskId)
        case let .responseValueComparison(taskId, `operator`, value):
            .responseValueComparison(taskId: taskId, operator: `operator`, value: value)
        case .expression(let expression):
            .expression(expression)
        }
    }

    init(_ condition: Questionnaire.Condition) {
        self = switch condition {
        case .not(let inner):
            Self.negation(of: Self(inner))
        case .any(let conditions):
            Self.disjunction(of: conditions)
        case .all(let conditions):
            Self.conjunction(of: conditions)
        case .hasResponse(let taskId):
            .hasResponse(taskId: taskId)
        case .isMissingResponse(let taskId):
            .isMissingResponse(taskId: taskId)
        case let .responseValueComparison(taskId, `operator`, value):
            .responseValueComparison(taskId: taskId, operator: `operator`, value: value)
        case .expression(let expression):
            .expression(expression)
        }
    }

    private static func negation(of condition: Self) -> Self {
        switch condition {
        case .not(let inner):
            inner
        case .all([]):
            .any([])
        case .any([]):
            .all([])
        default:
            .not(condition)
        }
    }

    private static func disjunction(of conditions: Set<Questionnaire.Condition>) -> Self {
        let conditions = conditions.reduce(into: Set<Self>()) { result, condition in
            let condition = Self(condition)
            if case .any(let inner) = condition {
                result.formUnion(inner)
            } else {
                result.insert(condition)
            }
        }
        if conditions.contains(.all([])) {
            return .all([])
        }
        return conditions.count == 1 ? conditions.first ?? .any([]) : .any(conditions)
    }

    private static func conjunction(of conditions: Set<Questionnaire.Condition>) -> Self {
        let conditions = conditions.reduce(into: Set<Self>()) { result, condition in
            let condition = Self(condition)
            if case .all(let inner) = condition {
                result.formUnion(inner)
            } else {
                result.insert(condition)
            }
        }
        if conditions.contains(.any([])) {
            return .any([])
        }
        return conditions.count == 1 ? conditions.first ?? .all([]) : .all(conditions)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.not(lhs), .not(rhs)):
            lhs == rhs
        case let (.any(lhs), .any(rhs)), let (.all(lhs), .all(rhs)):
            lhs == rhs
        case let (.hasResponse(lhs), .hasResponse(rhs)), let (.isMissingResponse(lhs), .isMissingResponse(rhs)),
             let (.expression(lhs), .expression(rhs)):
            ExactText(lhs) == ExactText(rhs)
        case let (.responseValueComparison(lhsTask, lhsOperator, lhsValue), .responseValueComparison(rhsTask, rhsOperator, rhsValue)):
            ExactText(lhsTask) == ExactText(rhsTask) && lhsOperator == rhsOperator && lhsValue == rhsValue
        default:
            false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .not(let inner):
            hasher.combine(0)
            hasher.combine(inner)
        case .any(let conditions):
            hasher.combine(1)
            hasher.combine(conditions)
        case .all(let conditions):
            hasher.combine(2)
            hasher.combine(conditions)
        case .hasResponse(let taskId):
            hasher.combine(3)
            hasher.combine(ExactText(taskId))
        case .isMissingResponse(let taskId):
            hasher.combine(4)
            hasher.combine(ExactText(taskId))
        case let .responseValueComparison(taskId, `operator`, value):
            hasher.combine(5)
            hasher.combine(ExactText(taskId))
            hasher.combine(`operator`)
            hasher.combine(value)
        case .expression(let expression):
            hasher.combine(6)
            hasher.combine(ExactText(expression))
        }
    }
}
