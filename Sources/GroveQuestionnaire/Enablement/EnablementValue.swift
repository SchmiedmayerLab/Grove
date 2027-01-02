//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


/// Whether a condition holds; unknown while it cannot be evaluated or the answers leave it open.
package enum EnablementOutcome: Sendable, Hashable {
    case met
    case notMet
    case unknown

    package init(_ holds: Bool) {
        self = holds ? .met : .notMet
    }

    package static prefix func ! (outcome: Self) -> Self {
        switch outcome {
        case .met: .notMet
        case .notMet: .met
        case .unknown: .unknown
        }
    }

    /// Met if any outcome is, unknown if none is met and any is unknown, and otherwise not met.
    package static func any(_ outcomes: some Sequence<Self>) -> Self {
        var result = notMet
        for outcome in outcomes where outcome != .notMet {
            guard outcome == .unknown else {
                return .met
            }
            result = .unknown
        }
        return result
    }

    /// Not met if any outcome is not, unknown if every other one is met and any is unknown, and otherwise met.
    package static func all(_ outcomes: some Sequence<Self>) -> Self {
        !any(outcomes.lazy.map { !$0 })
    }
}


/// The operators of FHIR R4 `enableWhen.operator`, by their codes.
package enum EnablementOperator: String, Sendable {
    case exists
    case equal = "="
    case notEqual = "!="
    case greaterThan = ">"
    case lessThan = "<"
    case greaterThanOrEqual = ">="
    case lessThanOrEqual = "<="

    /// Whether the operator compares the order of two values.
    package var isOrdered: Bool {
        switch self {
        case .exists, .equal, .notEqual: false
        case .greaterThan, .lessThan, .greaterThanOrEqual, .lessThanOrEqual: true
        }
    }

    fileprivate func holds(for order: ComparisonResult) -> Bool {
        switch self {
        case .greaterThan: order == .orderedDescending
        case .lessThan: order == .orderedAscending
        case .greaterThanOrEqual: order != .orderedAscending
        case .lessThanOrEqual: order != .orderedDescending
        case .exists, .equal, .notEqual: false
        }
    }
}


/// An answer, or the value a condition compares it with.
///
/// The form and the rules for exported responses translate their values into this type, so both decide alike.
package enum EnablementValue: Sendable {
    case boolean(Bool)
    case number(Decimal)
    case string(String)
    case uri(String)
    case coding(system: String?, code: String?)
    case quantity(Quantity)
    case temporal(EnablementTemporal, kind: EnablementTemporal.Kind)
    case reference(String?)
    /// A value no condition compares, such as an attachment or a date the calendar does not have.
    case other

    /// The order of an answer relative to the value of a condition.
    package enum Ordering: Sendable {
        case ordered(ComparisonResult)
        /// The values could have an order, but their precision or unit leaves it open.
        case unknown
        /// The values are of different kinds and have no order.
        case incomparable
    }

    package struct Quantity: Sendable {
        package let value: Decimal?
        package let system: String?
        package let code: String?
        package let unit: String?
        /// Whether the quantity has a comparator, which makes its value a bound.
        package let hasComparator: Bool

        private var isCoded: Bool {
            system?.isEmpty == false && code?.isEmpty == false
        }

        /// Whether the quantity has a unit code without the system that defines it, which qty-3 forbids.
        package var isPartlyCoded: Bool {
            code != nil && system?.isEmpty != false
        }

        package init(value: Decimal?, system: String?, code: String?, unit: String?, hasComparator: Bool = false) {
            self.value = value
            self.system = system
            self.code = code
            self.unit = unit
            self.hasComparator = hasComparator
        }

        /// Whether the units are the same, as the Questionnaire Exchange guide decides: coded units by code and
        /// system, units without either by their text, and never a coded unit and an uncoded one.
        private func hasSameUnit(as other: Self) -> Bool {
            if isCoded, other.isCoded {
                return FHIRComparison.isSameText(system, other.system) && FHIRComparison.isSameText(code, other.code)
            }
            return [system, code, other.system, other.code].allSatisfy { $0 == nil } && FHIRComparison.isSameText(unit, other.unit)
        }

        fileprivate func equals(_ other: Self) -> EnablementOutcome {
            guard !hasComparator, !other.hasComparator else {
                return .unknown
            }
            guard let value, let otherValue = other.value else {
                return .notMet
            }
            return .init(value == otherValue && hasSameUnit(as: other))
        }

        /// Only quantities in the same coded unit have an order: a text does not identify a unit, and units are not
        /// converted.
        fileprivate func order(comparedTo threshold: Self) -> Ordering {
            guard !hasComparator, !threshold.hasComparator, isCoded, hasSameUnit(as: threshold), let value,
                  let thresholdValue = threshold.value else {
                return .unknown
            }
            return .ordered(EnablementValue.order(value, thresholdValue))
        }
    }

    /// The bytes of text a comparison with the value may read: its strings, codes and units, and the digits of a fraction
    /// of a second. A comparison reads at most those of the shorter value.
    package var textLength: Int {
        switch self {
        case .string(let text), .uri(let text): text.utf8.count
        case let .coding(system, code): (system?.utf8.count ?? 0) + (code?.utf8.count ?? 0)
        case .quantity(let quantity):
            (quantity.system?.utf8.count ?? 0) + (quantity.code?.utf8.count ?? 0) + (quantity.unit?.utf8.count ?? 0)
        case .temporal(let temporal, _): temporal.fraction.utf8.count
        case .reference(let reference): reference?.utf8.count ?? 0
        case .boolean, .number, .other: 0
        }
    }

    /// Whether the ordered operators can compare with this value.
    package var hasOrder: Bool {
        switch self {
        case .number, .temporal, .quantity: true
        case .boolean, .string, .uri, .coding, .reference, .other: false
        }
    }

    private var isTemporal: Bool {
        if case .temporal = self { true } else { false }
    }

    package static func order<Value: Comparable>(_ left: Value, _ right: Value) -> ComparisonResult {
        left < right ? .orderedAscending : left > right ? .orderedDescending : .orderedSame
    }

    /// The outcome of a condition over the answers of its question.
    ///
    /// `exists` asks only whether there is an answer. `!=` holds when no answer equals the value, so also without an
    /// answer; `=` and the ordered operators hold when at least one answer satisfies them.
    package static func test(_ operation: EnablementOperator, expected: Self, answers: [Self]) -> EnablementOutcome {
        test(operation, expected: expected, answers: answers) { (_: Self) throws(Never) in }
    }

    /// ``test(_:expected:answers:)``, calling `visit` with each answer before it compares it; it stops at the first
    /// answer that decides.
    package static func test<Failure: Error>(
        _ operation: EnablementOperator,
        expected: Self,
        answers: [Self],
        visit: (Self) throws(Failure) -> Void
    ) throws(Failure) -> EnablementOutcome {
        /// Met if any answer meets `outcome`, unknown if none does and any is unknown, and otherwise not met.
        func any(_ outcome: (Self) -> EnablementOutcome) throws(Failure) -> EnablementOutcome {
            var result = EnablementOutcome.notMet
            for answer in answers {
                try visit(answer)
                switch outcome(answer) {
                case .met: return .met
                case .unknown: result = .unknown
                case .notMet: break
                }
            }
            return result
        }
        switch operation {
        case .exists:
            guard case .boolean(let exists) = expected else {
                return .unknown
            }
            return .init(answers.isEmpty != exists)
        case .equal:
            return try any { $0.equals(expected) }
        case .notEqual:
            return !(try any { $0.equals(expected) })
        case .greaterThan, .lessThan, .greaterThanOrEqual, .lessThanOrEqual:
            guard expected.hasOrder else {
                return .unknown
            }
            return try any { answer in
                switch answer.order(comparedTo: expected) {
                case .ordered(let order): .init(operation.holds(for: order))
                case .unknown: .unknown
                // A time has no order to a date, which the guide leaves open.
                case .incomparable where answer.isTemporal && expected.isTemporal: .unknown
                // Such as an open choice's free text, which is neither above nor below the number its condition states.
                case .incomparable: .notMet
                }
            }
        }
    }

    /// Whether the answer equals the value of a condition. Values of different kinds are not equal, and a coding equals
    /// another only when system and code are both equal. Text is compared as written, without Unicode normalization.
    private func equals(_ expected: Self) -> EnablementOutcome {
        switch (self, expected) {
        case let (.boolean(answer), .boolean(value)):
            return .init(answer == value)
        case let (.string(answer), .string(value)), let (.uri(answer), .uri(value)):
            return .init(FHIRComparison.isSameText(answer, value))
        case let (.coding(system, code), .coding(expectedSystem, expectedCode)):
            guard let code, let expectedCode else {
                return .notMet
            }
            return .init(FHIRComparison.isSameText(code, expectedCode) && FHIRComparison.isSameText(system, expectedSystem))
        case let (.reference(answer), .reference(value)):
            return .init(answer != nil && FHIRComparison.isSameText(answer, value))
        case let (.quantity(answer), .quantity(value)):
            return answer.equals(value)
        default:
            return switch order(comparedTo: expected) {
            case .ordered(let order): .init(order == .orderedSame)
            case .unknown: .unknown
            case .incomparable: .notMet
            }
        }
    }

    private func order(comparedTo expected: Self) -> Ordering {
        switch (self, expected) {
        case let (.number(answer), .number(value)):
            .ordered(Self.order(answer, value))
        case let (.temporal(_, answerKind), .temporal(_, valueKind)) where (answerKind == .time) != (valueKind == .time):
            // Such as a time option of a choice that also has date options.
            .incomparable
        case let (.temporal(answer, answerKind), .temporal(value, valueKind)):
            // FHIR's date and dateTime do not stand in for each other.
            (answerKind == valueKind ? answer.compare(to: value) : nil).map(Ordering.ordered) ?? .unknown
        case let (.quantity(answer), .quantity(threshold)):
            answer.order(comparedTo: threshold)
        case (.other, _):
            // An answer that could not be read, such as a malformed date, could have had any value.
            .unknown
        default:
            .incomparable
        }
    }
}
