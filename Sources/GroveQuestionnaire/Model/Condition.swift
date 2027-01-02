//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
private import GroveFoundation


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire {
    /// Controls when a task or other questionnaire component should be enabled.
    ///
    /// Conditions allow establishing dependencies between ``Task``s within a ``Questionnaire``,
    /// and can be used to conditionally ask additional questions, based on e.g. a user's response to some other task.
    ///
    /// A condition may reference any other task in the questionnaire, including tasks that appear
    /// after the one it belongs to (matching FHIR's `enableWhen`, which places no ordering
    /// restriction on references). A condition that references a task that is itself currently
    /// disabled evaluates as if the referenced response were absent; one that references its own task or an
    /// unknown task cannot be evaluated. A task whose enablement is unknown is not shown, and the responses cannot be
    /// submitted while any enablement is unknown.
    ///
    /// A follow-up task occurs once for every option its choice task's stored answer selects, also while the choice task is
    /// disabled, and once without answers while it has no selection; beneath a disabled choice task every occurrence is
    /// disabled, and its answers count as absent for conditions that read them. A free-text answer and a selection that
    /// names no option add an occurrence each, after those of the options, which has no answers of its own. A condition
    /// reads the
    /// occurrence FHIR R4 names for `enableWhen.question`: the nearest occurrence on the ancestor axis,
    /// then on the preceding axis, then on the following axis, in document order, where the follow-up
    /// tasks of the selected options follow their choice task in the order of the options.
    ///
    /// ## Topics
    ///
    /// ### Conditions
    /// - ``not(_:)``
    /// - ``any(_:)``
    /// - ``all(_:)``
    /// - ``none``
    /// - ``true``
    /// - ``false``
    /// - ``init(booleanLiteral:)``
    /// - ``hasResponse(taskId:)``
    /// - ``isMissingResponse(taskId:)``
    /// - ``responseValueComparison(taskId:operator:value:)``
    ///
    /// ### Supporting Types
    /// - ``ComparisonOperator``
    /// - ``Value``
    public indirect enum Condition: ExpressibleByBooleanLiteral, Sendable {
        /// A condition that is satisfied if `nested` is not satisfied.
        case not(_ nested: Condition)
        
        /// A condition that is satisfied if any of its contained conditions are satisfied..
        ///
        /// If there are no nested conditions, `any` evaluates to `false`.
        case any(Set<Condition>)
        
        /// A condition that is satisfied if all of its contained conditions are satisfied.
        ///
        /// If there are no nested conditions, `all` evaluates to `true`.
        case all(Set<Condition>)
        
        /// A condition that is satisfied if a response exists for the task at `taskPath`.
        ///
        /// This condition only checks whether a response exists; it does not take the task's optionality into account.
        /// (Use ``isMissingResponse(taskId:)`` instead if you need that.)
        ///
        /// - parameter taskId: The id of a task within the questionnaire.
        case hasResponse(taskId: Task.ID)
        
        /// A condition that is satisfied if a response is currently missing for the  task at `taskPath`.
        ///
        /// - Note: This is not the opposite of ``hasResponse(taskId:)``.
        ///     For an optional task that doesn't have a response, this would evaluate to `false` (because the task isn't required, the response isn't missing),
        ///     whereas ``hasResponse(taskId:)`` would also evaluate to `false`, since it only checks for the existence of a response.
        case isMissingResponse(taskId: Task.ID)
        
        /// A condition that compares a task's response to some value.
        ///
        /// Integer and decimal values compare numerically with integer and decimal responses, without
        /// binary floating-point rounding, so a response of `80.5` satisfies `>= .integer(80)`.
        /// A ``Value/SCMCOption(id:)`` stands for the value of the option with exactly that id, and naming no option
        /// makes the condition one that cannot be evaluated.
        ///
        /// - Note: Not all comparisons make sense for all question types. A value of a type the question's answers
        ///     cannot be compared with, such as a string for a boolean question, a string for a choice of codings, or a
        ///     decimal for integer options,
        ///     makes the condition one that cannot be evaluated. Such a condition satisfies no operator,
        ///     ``ComparisonOperator/notEqual`` included, and leaves the task's enablement unknown; within ``all(_:)``
        ///     and ``any(_:)`` the other conditions still decide where they suffice. A comparison whose outcome the
        ///     values leave open, such as a full date against `2024` or a quantity in another unit, is unknown too.
        ///     A reference to the task itself, to a task it encloses, or to a task whose enablement depends on it is a
        ///     dependency cycle instead, which leaves the task's enablement unknown whatever its other conditions state.
        ///
        /// - parameter taskId: The id of the task whose response should be inspected.
        /// - parameter operator: The comparison operation
        /// - parameter value: The value against which the task's response should be compared
        case responseValueComparison(taskId: Task.ID, operator: ComparisonOperator, value: Value)

        /// A condition evaluated by the questionnaire's ``QuestionnaireExpressionEngine``
        /// (SDC `enableWhenExpression`). An empty result does not hold; without an engine, when the expression fails, or
        /// when its result is neither empty nor exactly one boolean, the outcome is unknown.
        case expression(String)
        
        
        /// Models https://hl7.org/fhir/valueset-questionnaire-enable-operator.html
        ///
        /// - Note: This enum intentionally does not implement the `exists` operation.
        ///     Use ``Questionnaire/Condition/hasResponse(taskId:)`` instead.
        public enum ComparisonOperator: Hashable, Sendable {
            /// True if at least one answer has a value that is equal to the enableWhen answer
            case equal
            /// True if no answer has a value that is equal to the enableWhen answer.
            ///
            /// This also holds when the referenced question has no answer, matching FHIR's enableWhen semantics.
            /// `.not(.responseValueComparison(…, .equal, …))` decides alike: where equality is open, such as for a
            /// full date against `2024`, both are unknown.
            case notEqual
            /// True if at least one answer has a value that is less than the enableWhen answer
            case lessThan
            /// True if at least one answer has a value that is greater than the enableWhen answer
            case greaterThan
            /// True if at least one answer has a value that is less or equal to the enableWhen answer
            case lessThanOrEqual
            /// True if at least one answer has a value that is greater or equal to the enableWhen answer
            case greaterThanOrEqual
        }

        /// The FHIR type of a ``Temporal`` value.
        public enum TemporalType: Hashable, Sendable {
            case date
            case dateTime
            case time
        }

        /// A FHIR `date`, `dateTime` or `time` a condition compares with, with the precision its text states.
        ///
        /// The digits after the second's decimal point count as written, trailing zeros included: `12:00:00.0` covers a
        /// tenth of a second and `12:00:00` the whole second, so neither equals the other. A second of 60 is a leap
        /// second, which follows second 59 and precedes the next minute.
        public struct Temporal: Hashable, Sendable {
            /// The FHIR type; `nil` takes the type of the question's answers, which is the type an export writes.
            ///
            /// A value of another type than the question's answers compares with none of them.
            public let type: TemporalType?
            /// The year down to the second as far as the value states them, and the time zone of a date and time with a
            /// time of day. Never a nanosecond: ``secondFraction`` states the fraction.
            public let components: DateComponents
            /// The digits after the second's decimal point as written; empty for a whole second.
            public let secondFraction: String

            /// A value of `type` with the fraction `secondFraction` states, or else the nanosecond of `components` when
            /// they state a time of day; `nil` when it cannot be one:
            /// - `secondFraction` is not ASCII digits;
            /// - a leap second has a fraction or a nanosecond, or a value without a time of day has a fraction;
            /// - the components do not fit the type: a date without a year or with a time of day, a time with a date or
            ///   without an hour, or a date and time with a time of day but without a day.
            public init?(type: TemporalType?, components: DateComponents, secondFraction: String? = nil) {
                guard components.second != 60 || (components.nanosecond ?? 0) == 0 else {
                    return nil
                }
                // A nanosecond counts only where a time of day is stated, as in answers and options.
                let secondFraction = secondFraction ?? (components.hour == nil ? "" : components.fractionDigits)
                var components = components
                components.nanosecond = nil
                let hasDate = components.year != nil
                let hasTime = components.hour != nil
                let isValid = switch type {
                case .date: hasDate && !hasTime
                case .time: !hasDate && hasTime
                case .dateTime: hasDate && (!hasTime || components.day != nil)
                case nil: hasDate || hasTime
                }
                guard isValid, secondFraction.allSatisfy({ $0.isASCII && $0.isNumber }),
                      secondFraction.isEmpty || (hasTime && components.second != 60) else {
                    return nil
                }
                self.type = type
                self.components = components
                self.secondFraction = secondFraction
            }

            /// A value of the type the question's answers have, with the fraction `nanosecond` states; a value without a
            /// time of day has none.
            public init(_ components: DateComponents) {
                var whole = components
                whole.nanosecond = nil
                self.type = nil
                self.components = whole
                self.secondFraction = components.hour == nil ? "" : components.fractionDigits
            }
        }

        /// Value used in comparison conditions.
        public enum Value: Hashable, Sendable {
            case bool(Bool)
            /// An integer, compared numerically with integer and decimal responses.
            case integer(Int)
            /// A decimal, compared numerically with integer and decimal responses.
            ///
            /// It keeps the digits it was given, such as a FHIR `answerDecimal` or the literal in
            /// `.decimal(36.52)`, so that a comparison never depends on binary floating-point rounding.
            case decimal(Decimal)
            case string(String)
            /// A date, a time, or a date and time, with the precision its digits state.
            case temporal(Temporal)
            /// A quantity, compared against quantity responses in the same unit, as a FHIR `answerQuantity`.
            ///
            /// Units are not converted. A `code` without a `system` takes the system the question gives it, and
            /// without one counts as unit text, since FHIR records a unit code only together with its system.
            ///
            /// The ordered operators need a code and a system: they compare with responses in the same coded unit,
            /// and a response in any other unit, or a value with only `unit` text, leaves the comparison open.
            /// `equal` and `notEqual` always decide: coded units are the same when code and system are, and units
            /// without a code when their text is.
            case quantity(value: Decimal, system: URL? = nil, code: String? = nil, unit: String? = nil)
            /// A choice option, identified by its ``Questionnaire/Task/Kind-swift.struct/ChoiceConfig/Option/id``.
            ///
            /// For options created from FHIR codings, the id is `system|` followed by the code as
            /// ``Questionnaire/Task/Kind-swift.struct/ChoiceConfig/Option/token(_:)`` writes it, such as `urn:s|50%25`
            /// for the code `50%`, or the code as `token(_:)` writes it alone when the coding has no system, such as `50%25`,
            /// so matching honors the coding's system per FHIR enableWhen semantics. Read the id from the option instead of
            /// writing it.
            case SCMCOption(id: String)
            /// A coding, as a FHIR `answerCoding` states it, compared with the coding of a selected option by its system
            /// and code as written, also when no option offers it. An option without a coding has none other than its id.
            case coding(system: String?, code: String)

            /// A date, a time, or a date and time of the type the question's answers have; `nanosecond` states the
            /// fraction of the second.
            public static func date(_ components: DateComponents) -> Self {
                .temporal(Temporal(components))
            }

            /// A decimal with the digits `value` is written with: `.decimal(36.52)` equals an answer of 36.52.
            public static func decimal(_ value: some Numeric & LosslessStringConvertible) -> Self {
                .decimal(digits(of: value))
            }

            /// A quantity whose value has the digits `value` is written with.
            public static func quantity(
                value: some Numeric & LosslessStringConvertible,
                system: URL? = nil,
                code: String? = nil,
                unit: String? = nil
            ) -> Self {
                .quantity(value: digits(of: value), system: system, code: code, unit: unit)
            }

            private static func digits(of value: some Numeric & LosslessStringConvertible) -> Decimal {
                guard let decimal = Decimal(shortestDigitsOf: value) else {
                    preconditionFailure("A condition compares with a finite value within the range of Decimal, not \(value).")
                }
                return decimal
            }
        }
        
        /// The lack of a condition.
        ///
        /// Always evaluates to `true`.
        public static var none: Self {
            true
        }
        
        /// A `Condition` that is always true.
        public static var `true`: Self {
            true
        }
        
        /// A `Condition` that is always false.
        public static var `false`: Self {
            false
        }
        
        /// Creates a ``Condition`` that always evaluates to the specified boolean value.
        public init(booleanLiteral value: Bool) {
            self = value ? .all([]) : .any([])
        }
        
        /// Constructs a condition that is true iff two other conditions are true.
        public static func && (lhs: Self, rhs: Self) -> Self {
            .all(lhs.conjuncts.union(rhs.conjuncts))
        }
        
        /// Constructs a condition that is true iff either of other conditions is true.
        public static func || (lhs: Self, rhs: Self) -> Self {
            .any(lhs.disjuncts.union(rhs.disjuncts))
        }
        
        /// Negates a condition
        public static prefix func ! (rhs: Self) -> Self {
            .not(rhs)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Condition.Value {
    /// The value with its texts as exact characters.
    private enum Exact: Hashable {
        case bool(Bool)
        case integer(Int)
        case decimal(Decimal)
        case string(ExactText)
        case temporal(Questionnaire.Condition.Temporal)
        case quantity(value: Decimal, system: ExactText?, code: ExactText?, unit: ExactText?)
        case option(ExactText)
        case coding(system: ExactText?, code: ExactText)
    }

    private var exact: Exact {
        switch self {
        case .bool(let value): .bool(value)
        case .integer(let value): .integer(value)
        case .decimal(let value): .decimal(value)
        case .string(let value): .string(ExactText(value))
        case .temporal(let value): .temporal(value)
        case let .quantity(value, system, code, unit):
            .quantity(
                value: value,
                system: system.map { ExactText($0.absoluteString) },
                code: code.map(ExactText.init),
                unit: unit.map(ExactText.init)
            )
        case .SCMCOption(let id): .option(ExactText(id))
        case let .coding(system, code): .coding(system: system.map(ExactText.init), code: ExactText(code))
        }
    }

    /// Whether the values are the same, with texts of the same characters: canonically equivalent texts can differ, as FHIR
    /// compares strings.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.exact == rhs.exact
    }

    /// Hashes the value with its texts as exact characters.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(exact)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Condition: Hashable {
    /// Determines whether two conditions are semantically equivalent. Task ids, values and expressions compare by their exact
    /// characters.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        SimplifiedCondition(lhs) == SimplifiedCondition(rhs)
    }

    public func hash(into hasher: inout Hasher) {
        SimplifiedCondition(self).hash(into: &hasher)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Condition {
    /// The conditions that all have to hold for this one. Combined conditions stay flat through them.
    private var conjuncts: Set<Self> {
        if case .all(let conditions) = self {
            conditions
        } else {
            [self]
        }
    }

    /// The conditions of which one has to hold for this one.
    private var disjuncts: Set<Self> {
        if case .any(let conditions) = self {
            conditions
        } else {
            [self]
        }
    }

    /// The first task whose response the condition reads that `matches`, given whether the condition compares its value
    /// rather than asking whether it has one. The conditions still to visit are kept in an array.
    package func firstReference(where matches: (Questionnaire.Task.ID, _ isComparison: Bool) -> Bool) -> Questionnaire.Task.ID? {
        var pending = [self]
        while let condition = pending.popLast() {
            switch condition {
            case .not(let nested):
                pending.append(nested)
            case .any(let nested), .all(let nested):
                pending.append(contentsOf: nested)
            case .hasResponse(let taskId), .isMissingResponse(let taskId):
                if matches(taskId, false) {
                    return taskId
                }
            case let .responseValueComparison(taskId, _, _):
                if matches(taskId, true) {
                    return taskId
                }
            case .expression:
                break
            }
        }
        return nil
    }

    /// The first option a comparison names, with its task, for which `matches` holds.
    package func firstComparedOption(where matches: (Questionnaire.Task.ID, String) -> Bool) -> (taskId: Questionnaire.Task.ID, optionId: String)? {
        var pending = [self]
        while let condition = pending.popLast() {
            switch condition {
            case .not(let nested):
                pending.append(nested)
            case .any(let nested), .all(let nested):
                pending.append(contentsOf: nested)
            case let .responseValueComparison(taskId, _, .SCMCOption(optionId)):
                if matches(taskId, optionId) {
                    return (taskId, optionId)
                }
            case .hasResponse, .isMissingResponse, .responseValueComparison, .expression:
                break
            }
        }
        return nil
    }

    package func simplified() -> Self {
        SimplifiedCondition(self).condition
    }
}
