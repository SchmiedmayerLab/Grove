//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(Darwin)
public import Foundation
#else
import Foundation
#endif


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionnaireResponses {
    #if canImport(Darwin)
    /// What a rejected response says to the participant: a resource the view resolves in its own locale.
    ///
    /// The alias is `String` off Apple platforms. That is safe: it is a new name that never shadows Foundation's type,
    /// and here it is exactly the `LocalizedStringResource` the cases carried on main.
    public typealias ResponseValidationMessage = LocalizedStringResource
    #else
    /// What a rejected response says to the participant: the message itself.
    ///
    /// There is no catalogue to resolve against off Apple platforms, and these messages are authored
    /// as text, so the literal is already the finished message.
    public typealias ResponseValidationMessage = String
    #endif

    public enum ResponseValidationResult: Sendable {
        /// The response provided for the task is ok.
        case ok
        /// The response provided for the task is invalid.
        case invalid(message: ResponseValidationMessage)
        /// The response is on its way but not there yet, such as "Other" chosen with nothing typed. Unlike an
        /// invalid one, the page says so only once the participant tries to move on, as for a missing answer.
        case incomplete(message: ResponseValidationMessage)

        #if canImport(Darwin)
        /// How a message is written in this package: a catalogue key with its arguments.
        typealias MessageLiteral = String.LocalizationValue
        #else
        /// How a message is written in this package: the finished text, there being no catalogue.
        typealias MessageLiteral = String
        #endif
        
        package var isOk: Bool {
            switch self {
            case .ok:
                true
            case .invalid, .incomplete:
                false
            }
        }
        
        var isInvalid: Bool {
            switch self {
            case .ok, .incomplete:
                false
            case .invalid:
                true
            }
        }
        
        /// Creates a ``invalid(message:)`` localized to the specified bundle.
        ///
        /// - Important: Use this function when creating `invalid` results within the package, to ensure that the localization is picked up correctly.
        static func invalid(message: MessageLiteral, bundle: Bundle) -> Self {
            #if canImport(Darwin)
            .invalid(message: LocalizedStringResource(message, bundle: bundle))
            #else
            .invalid(message: message)
            #endif
        }

        /// Creates a ``incomplete(message:)`` localized to the specified bundle.
        static func incomplete(message: MessageLiteral, bundle: Bundle) -> Self {
            #if canImport(Darwin)
            .incomplete(message: LocalizedStringResource(message, bundle: bundle))
            #else
            .incomplete(message: message)
            #endif
        }

        /// Creates a ``invalid(message:)`` from text the questionnaire itself authored, which is shown as written.
        static func invalid(authored message: String) -> Self {
            #if canImport(Darwin)
            .invalid(message: LocalizedStringResource(stringLiteral: message))
            #else
            .invalid(message: message)
            #endif
        }
    }
    
    
    /// The order of two dates or dates and times by the components they state, as the guide compares them.
    ///
    /// Two values of a date and time with a time of day compare as instants, by whole seconds and fraction digits.
    /// Otherwise they compare as far as both state year, month and day, so a day without a time equals any time on that
    /// day, and values that agree that far at different precision, such as 2026-08 and 2026-08-15, have no order.
    private static func order(
        _ left: DateComponents,
        _ right: DateComponents,
        style: Questionnaire.Task.Kind.DateTimeConfig.Style
    ) -> ComparisonResult? {
        if style == .dateAndTime, left.hour != nil, right.hour != nil {
            // By whole seconds and the digits of the fraction, as the pair rules compare them: a `Date` is too coarse.
            guard let leftValue = EnablementTemporal(left, fraction: left.fractionDigits, kind: .dateTime),
                  let rightValue = EnablementTemporal(right, fraction: right.fractionDigits, kind: .dateTime) else {
                return nil
            }
            return leftValue.compareAsBound(to: rightValue)
        }
        let leftDay = [left.year, left.month, left.day].prefix { $0 != nil }.compactMap(\.self)
        let rightDay = [right.year, right.month, right.day].prefix { $0 != nil }.compactMap(\.self)
        for (lhs, rhs) in zip(leftDay, rightDay) where lhs != rhs {
            return lhs < rhs ? .orderedAscending : .orderedDescending
        }
        return leftDay.count == rightDay.count && !leftDay.isEmpty ? .orderedSame : nil
    }

    /// Renders a date bound for a validation message with the components it states, so `2026-08` reads "August 2026".
    ///
    /// A day reads in the calendar of `base`, the participant's. A year or month without a day stays in the Gregorian
    /// `calendar` of the bound, since another calendar's months cover other days.
    static func formattedDate(_ bound: DateComponents, in calendar: Calendar, base: Date.FormatStyle = .dateTime) -> String {
        guard let date = calendar.date(from: bound) else {
            return bound.description
        }
        var style = base
        style.timeZone = calendar.timeZone
        guard bound.day == nil else {
            return date.formatted(bound.hour == nil ? style.year().month().day() : style)
        }
        style.calendar = calendar
        return date.formatted(bound.month == nil ? style.year() : style.year().month(.wide))
    }

    /// Renders an hour/minute/second bound like "9:30 AM" for a validation message.
    ///
    /// The components are anchored to the fixed reference date, not today: `date(bySettingHour:)`
    /// on a daylight-saving transition day can shift or skip the requested wall time.
    private static func formattedTime(hour: Int, minute: Int, second: Int) -> String? {
        Calendar.current
            .date(bySettingHour: hour, minute: minute, second: second, of: Date(timeIntervalSinceReferenceDate: 0))?
            .formatted(date: .omitted, time: .shortened)
    }

    /// Validates the task's response; an authored rule's message reads in `language`, or in the base language when `nil`.
    package func validateResponse( // swiftlint:disable:this function_body_length cyclomatic_complexity
        for task: Questionnaire.Task,
        in language: String? = nil
    ) -> ResponseValidationResult {
        guard hasResponse(for: task) else {
            // if no response exists, there is nothing that could be invalid.
            // were we to report this as being invalid, every questionnaire would,
            // the instant it's opened, turn bright red bc every question would complain about an invalid response
            return .ok
        }
        // Authored rules (FHIR targetConstraint): the expression must hold for the answer.
        if let engine = questionnaire.expressionEngine {
            for constraint in task.constraints where constraint.severity == .error {
                do {
                    if try engine.evaluateBoolean(constraint.expression, scope: .answer(task.id), in: self) == .false {
                        return .invalid(authored: constraint.humanDescription.resolved(in: language))
                    }
                } catch {
                    // A rule that cannot be evaluated proves nothing, so the answer stands;
                    // the failure is recorded so the instrument's author learns about it.
                    recordExpressionFailure(constraint.expression, for: task.id, error: error)
                }
            }
        }
        switch task.kind.variant {
        case .instructional:
            // instructional tasks never can have a response, so they're always ok
            return .ok
        case .boolean:
            // the user cannot provide an invalid response for boolean tasks
            return .ok
        case .choice(let config):
            // questionnaire-minOccurs/maxOccurs bound the selection count of multi-selects.
            let selectionCount = responses[task.id].value.choiceValue.selectedOptions.count
            if let minSelections = config.minSelections, selectionCount < minSelections {
                return .invalid(message: "Select at least \(minSelections) options", bundle: .module)
            }
            if let maxSelections = config.maxSelections, selectionCount > maxSelections {
                return .invalid(message: "Select at most \(maxSelections) options", bundle: .module)
            }
            if config.hasFreeTextOtherOption {
                guard let response = responses[task.id].value.choiceValue.freeTextOtherResponse else {
                    // this option isn't selected, so we're good
                    return .ok
                }
                guard !response.isEmpty else {
                    return .incomplete(message: "Missing response text for \"Other\" option", bundle: .module)
                }
                return .ok
            } else {
                // NOTE that we intentionally don't validate nested responses here.
                // it should only be possible to leave the nested response answering sheet,
                // if either all responses there are valid, or by canceling, in which case the responses there are discarded.
                return .ok
            }
        case .freeText(let config):
            guard let response = responses[task.id].value.stringValue else {
                return .ok
            }
            func isLengthValid(_ allowed: some RangeExpression<Int>) -> Bool {
                allowed.contains(response.count)
            }
            switch (config.minLength, config.maxLength) {
            case (.none, .none):
                break
            case (.some(let minLength), .none):
                if !isLengthValid(minLength...) {
                    return .invalid(message: "Too short: must be at least \(minLength) characters", bundle: .module)
                }
            case (.none, .some(let maxLength)):
                if !isLengthValid(...maxLength) {
                    return .invalid(message: "Too long: can be at most \(maxLength) characters", bundle: .module)
                }
            case let (.some(minLength), .some(maxLength)):
                guard maxLength >= minLength else {
                    break
                }
                if !isLengthValid(minLength...maxLength) {
                    return .invalid(message: "Length must be between \(minLength) and \(maxLength)", bundle: .module)
                }
            }
            let responseNSString = response as NSString
            let wholeStringRange = NSRange(location: 0, length: responseNSString.length)
            // FHIR regexes are anchored: the answer as a whole has to match, not some part of it.
            if let regex = config.regex, regex.rangeOfFirstMatch(in: response, range: wholeStringRange) != wholeStringRange {
                return config.expectedFormat
            }
            if config.expectsURL {
                guard let url = URL(string: response), url.scheme != nil else {
                    return config.expectedFormat
                }
            }
            return .ok
        case .dateTime(let config):
            // Answers and bounds are Gregorian; the device's calendar only shows them.
            let cal = Calendar.dateAnswers(in: .current)
            guard case let .date(components, secondFraction) = responses[task.id].value else {
                return .ok
            }
            // A value FHIR cannot write, such as a day the calendar does not have, is refused by the rule the export uses.
            let kind = config.style.temporalKind
            let fraction = components.fractionDigits(writtenAs: secondFraction, as: kind)
            guard EnablementTemporal(components, fraction: fraction, kind: kind) != nil else {
                return .invalid(message: "This isn't in the format this question expects", bundle: .module)
            }
            let response = components.withNanosecond(of: secondFraction)
            switch config.style {
            case .timeOnly:
                let response = (response.hour ?? 0, response.minute ?? 0, response.second ?? 0)
                if let minValue = config.minValue.map({ ($0.hour ?? 0, $0.minute ?? 0, $0.second ?? 0) }), !(response >= minValue) {
                    return .invalid(
                        message: "Must be after \(Self.formattedTime(hour: minValue.0, minute: minValue.1, second: minValue.2) ?? (config.minValue ?? .init()).description)",
                        bundle: .module
                    )
                }
                if let maxValue = config.maxValue.map({ ($0.hour ?? 0, $0.minute ?? 0, $0.second ?? 0) }), !(response <= maxValue) {
                    return .invalid(
                        message: "Must be before \(Self.formattedTime(hour: maxValue.0, minute: maxValue.1, second: maxValue.2) ?? (config.maxValue ?? .init()).description)",
                        bundle: .module
                    )
                }
                return .ok
            case .dateOnly, .dateAndTime:
                // A bound holds only when the answer provably lies within it, as in the pair rules.
                if let minValue = config.minValue,
                   Self.order(minValue, response, style: config.style).map({ $0 == .orderedDescending }) ?? true {
                    return .invalid(message: "Must be after \(Self.formattedDate(minValue, in: cal))", bundle: .module)
                }
                if let maxValue = config.maxValue,
                   Self.order(response, maxValue, style: config.style).map({ $0 == .orderedDescending }) ?? true {
                    return .invalid(message: "Must be before \(Self.formattedDate(maxValue, in: cal))", bundle: .module)
                }
                return .ok
            }
        case .numeric(let config):
            guard let response = responses[task.id].value.numberValue else {
                return .ok
            }
            // Formatted, not interpolated: a bound of 100 is stored as a Double and reads back as
            // "100.0", and one that came from a division drags a dozen decimals in with it.
            if let minimum = config.minimum, response < minimum {
                return .invalid(message: "Must be at least \(minimum.formatted(.number))", bundle: .module)
            }
            if let maximum = config.maximum, response > maximum {
                return .invalid(message: "Must be at most \(maximum.formatted(.number))", bundle: .module)
            }
            if let maxDecimalPlaces = config.maxDecimalPlaces {
                let fmtNormal = response.formatted(.number)
                let fmtLimit = response.formatted(.number.precision(.fractionLength(Int(maxDecimalPlaces))))
                return fmtNormal == fmtLimit
                    ? .ok
                    : .invalid(message: "Limited to \(maxDecimalPlaces) decimal places", bundle: .module)
            }
            return .ok
        case .fileAttachment(let config):
            if let maxSize = config.maxSize,
               let attachments = responses[task.id].value.attachmentsValue,
               let oversized = attachments.first(where: { ($0.size ?? 0) > maxSize }) {
                let limit = ByteCountFormatStyle().format(Int64(maxSize))
                return .invalid(message: "'\(oversized.filename)' exceeds the maximum file size of \(limit)", bundle: .module)
            }
            return .ok
        case let .custom(questionKind, config):
            return questionKind.validate(response: responses[task.id], for: config)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Questionnaire.Task.Kind.FreeTextConfig {
    /// What the answer is supposed to look like, said in terms of the answer.
    ///
    /// The rule that rejected it is a regular expression or a URL parse, and neither tells the
    /// participant anything. What the question is asking for does, and the keyboard the question
    /// asks for is the authored declaration of that.
    fileprivate var expectedFormat: QuestionnaireResponses.ResponseValidationResult {
        if expectsURL || keyboard == .url {
            return .invalid(message: "Enter a web address, like https://example.org", bundle: .module)
        }
        switch keyboard {
        case .email:
            return .invalid(message: "Enter an email address, like name@example.org", bundle: .module)
        case .phone:
            return .invalid(message: "Enter a phone number", bundle: .module)
        case .number:
            return .invalid(message: "Enter a number", bundle: .module)
        case .url, .none:
            return .invalid(message: "This isn't in the format this question expects", bundle: .module)
        }
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension QuestionKindDefinition {
    fileprivate static func validate(
        response: QuestionnaireResponses.Response,
        for config: any QuestionKindConfig
    ) -> QuestionnaireResponses.ResponseValidationResult {
        guard let config = config as? Config else {
            return .invalid(message: "Internal Error", bundle: .module)
        }
        return self.validate(response: response, for: config)
    }
}
