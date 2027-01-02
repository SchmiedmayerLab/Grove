//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2022 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import FHIRPathParser
public import Foundation
public import ModelsR4


/// A present Questionnaire bound is malformed and cannot be represented faithfully.
///
/// Absence remains a valid `nil` result. These errors distinguish absence from a corrupt or
/// unsupported bound so a renderer never silently widens the range the author specified.
public enum QuestionnaireItemBoundError: Error, Equatable, Sendable {
    case repeatedExtension(url: String, count: Int)
    case missingValue(url: String)
    case unsupportedValue(url: String)
    case invalidNumber(url: String)
    case invalidFHIRPath(url: String, expression: String, reason: String)
}


extension FHIRTypeWithExtensions {
    /// The element's scoring weight from `itemWeight`, or the retired `ordinalValue` it replaced.
    public var itemWeight: Decimal? {
        let urls: [FHIRPrimitive<FHIRURI>] = [
            "http://hl7.org/fhir/StructureDefinition/itemWeight",
            "http://hl7.org/fhir/StructureDefinition/ordinalValue"
        ]
        for url in urls {
            if case let .decimal(value) = extensions(for: url).first?.value, let decimal = value.value?.decimal {
                return decimal
            }
        }
        return nil
    }

    /// The `questionnaire-optionExclusive` flag on an answer option.
    public var isExclusiveOption: Bool {
        if case let .boolean(value) = extensions(
            for: "http://hl7.org/fhir/StructureDefinition/questionnaire-optionExclusive"
        ).first?.value {
            value.value?.bool ?? false
        } else {
            false
        }
    }
}


extension FHIRPrimitive where PrimitiveType == FHIRString {
    private static let translationURL = "http://hl7.org/fhir/StructureDefinition/translation"

    /// The string's `translation` extensions (the FHIR mechanism for multilingual resources), keyed by BCP 47 language tag.
    ///
    /// Setting it replaces every `translation` extension, writing one per language in tag order and keeping the string's other extensions.
    public var translations: [String: String] {
        get {
            var translations: [String: String] = [:]
            for translation in `extension` ?? [] where translation.url.value?.url.absoluteString == Self.translationURL {
                guard case let .code(language)? = translation.extension?.first(where: { $0.url.value?.url.absoluteString == "lang" })?.value,
                      let language = language.value?.string else {
                    continue
                }
                switch translation.extension?.first(where: { $0.url.value?.url.absoluteString == "content" })?.value {
                case .string(let content), .markdown(let content):
                    translations[language] = content.value?.string
                default:
                    continue
                }
            }
            return translations
        }
        set {
            let others = (`extension` ?? []).filter { $0.url.value?.url.absoluteString != Self.translationURL }
            let translations = newValue.sorted { $0.key < $1.key }.map { language, content in
                var translation = Extension(url: FHIRPrimitive<FHIRURI>(FHIRURI(stringLiteral: Self.translationURL)))
                translation.extension = [
                    Extension(url: "lang", value: .code(FHIRPrimitive(FHIRString(language)))),
                    Extension(url: "content", value: .string(FHIRPrimitive(FHIRString(content))))
                ]
                return translation
            }
            `extension` = others + translations
            if `extension`?.isEmpty == true {
                `extension` = nil
            }
        }
    }
}


extension QuestionnaireItem {
    /// Supported FHIR extensions for QuestionnaireItems
    private enum SupportedExtensions {
        static let itemControl = "http://hl7.org/fhir/StructureDefinition/questionnaire-itemControl"
        static let questionnaireUnit = "http://hl7.org/fhir/StructureDefinition/questionnaire-unit"
        static let regex = "http://hl7.org/fhir/StructureDefinition/regex"
        static let sliderStepValue = "http://hl7.org/fhir/StructureDefinition/questionnaire-sliderStepValue"
        static let maxDecimalPlaces = "http://hl7.org/fhir/StructureDefinition/maxDecimalPlaces"
        static let minValue = "http://hl7.org/fhir/StructureDefinition/minValue"
        static let maxValue = "http://hl7.org/fhir/StructureDefinition/maxValue"
        static let hidden = "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden"
        static let entryFormat = "http://hl7.org/fhir/StructureDefinition/entryFormat"
    }

    /// Is the question hidden
    /// - Returns: A boolean representing whether the question should be shown to the user
    public var hidden: Bool {
        guard let hiddenExtension = getExtensionInQuestionnaireItem(url: SupportedExtensions.hidden),
              case let .boolean(booleanValue) = hiddenExtension.value,
              let isHidden = booleanValue.value?.bool as? Bool else {
            return false
        }
        return isHidden
    }

    /// Defines the control type for the answer for a question
    /// - Returns: A code representing the control type (i.e. slider)
    public var itemControl: String? {
        guard let itemControlExtension = getExtensionInQuestionnaireItem(url: SupportedExtensions.itemControl),
              case let .codeableConcept(concept) = itemControlExtension.value,
              let itemControlCode = concept.coding?.first?.code?.value?.string else {
            return nil
        }
        return itemControlCode
    }
    
    /// The minimum value for a numerical answer.
    ///
    /// Reads the core `minValue` extension, falling back to SDC's unit-aware
    /// `minQuantity` (whose unit is assumed to match the question's).
    /// - Returns: An optional `NSNumber` containing the minimum value allowed.
    public var minValue: NSNumber? {
        get throws {
            if try uniqueExtension(url: SupportedExtensions.minValue) != nil {
                return try numericMinMaxValue(url: SupportedExtensions.minValue)
            }
            return try numericMinMaxValue(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-minQuantity"
            )
        }
    }

    /// The maximum value for a numerical answer.
    ///
    /// Reads the core `maxValue` extension, falling back to SDC's unit-aware
    /// `maxQuantity` (whose unit is assumed to match the question's).
    /// - Returns: An optional `NSNumber` containing the maximum value allowed.
    public var maxValue: NSNumber? {
        get throws {
            if try uniqueExtension(url: SupportedExtensions.maxValue) != nil {
                return try numericMinMaxValue(url: SupportedExtensions.maxValue)
            }
            return try numericMinMaxValue(
                url: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-maxQuantity"
            )
        }
    }
    
    /// The maximum number of decimal places for a decimal answer.
    /// - Returns: An optional `NSNumber` representing the maximum number of digits to the right of the decimal place.
    public var maximumDecimalPlaces: NSNumber? {
        guard let maxDecimalPlacesExtension = getExtensionInQuestionnaireItem(url: SupportedExtensions.maxDecimalPlaces),
              case let .integer(integerValue) = maxDecimalPlacesExtension.value,
              let maxDecimalPlaces = integerValue.value?.integer as? Int32 else {
            return nil
        }
        return NSNumber(value: maxDecimalPlaces)
    }

    /// The offset between numbers on a numerical slider
    /// - Returns: An optional `NSNumber` representing the size of each discrete offset on the scale.
    public var sliderStepValue: NSNumber? {
        guard let sliderStepValueExtension = getExtensionInQuestionnaireItem(url: SupportedExtensions.sliderStepValue),
              case let .integer(integerValue) = sliderStepValueExtension.value,
              let sliderStepValue = integerValue.value?.integer as? Int32 else {
            return nil
        }
        return NSNumber(value: sliderStepValue)
    }
    
    /// The unit of a quantity answer type.
    /// - Returns: An optional `String` containing the unit (i.e. cm) if it was provided.
    public var unit: String? {
        unitCoding?.code?.value?.string
    }

    /// The full `questionnaire-unit` coding of a quantity answer type, preserving
    /// system and display alongside the code so answers can carry the coded unit.
    public var unitCoding: Coding? {
        guard let unitExtension = getExtensionInQuestionnaireItem(url: SupportedExtensions.questionnaireUnit),
              case let .coding(coding) = unitExtension.value else {
            return nil
        }
        return coding
    }
    
    /// The regular expression specified for validating a text input in a question.
    ///
    /// Absence returns `nil`; a present repeated, mistyped, valueless, or invalid expression throws
    /// so conversion cannot silently widen the author's constraint.
    public var validationRegularExpression: NSRegularExpression? {
        get throws {
            let matches = extensions(for: SupportedExtensions.regex)
            guard matches.count <= 1 else {
                throw QuestionnaireItemRegexError.repeatedExtension(count: matches.count)
            }
            guard let regexExtension = matches.first else {
                return nil
            }
            guard let value = regexExtension.value else {
                throw QuestionnaireItemRegexError.missingValue
            }
            guard case .string(let string) = value else {
                throw QuestionnaireItemRegexError.unsupportedValue
            }
            guard let pattern = string.value?.string else {
                throw QuestionnaireItemRegexError.missingValue
            }
            do {
                return try NSRegularExpression(pattern: pattern)
            } catch {
                throw QuestionnaireItemRegexError.invalidPattern(pattern)
            }
        }
    }
    
    /// The authored human guidance on the first current `targetConstraint`.
    public var validationMessage: String? {
        extensions(for: "http://hl7.org/fhir/StructureDefinition/targetConstraint")
            .first?
            .extension?
            .first { $0.url.value?.url.absoluteString == "human" }?
            .value?
            .stringValue?
            .value?
            .string
    }

    /// The placeholder text associated with the questionaire item.
    public var placeholderText: String? {
        extensions(for: SupportedExtensions.entryFormat).first?.value?.stringValue?.value?.string
    }

    /// The code from the current SDC keyboard extension.
    public var keyboardTypeRawValue: String? {
        guard case .coding(let coding)? = extensions(
            for: "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-keyboard"
        ).first?.value else {
            return nil
        }
        return coding.code?.value?.string
    }

    /// No Grove extension assigns UIKit-specific autocapitalization behavior.
    public var autocapitalizeRawValue: String? { nil }

    /// No Grove extension assigns UIKit-specific text-content behavior.
    public var autocompleteRawValue: String? { nil }

    /// The minimum value for a date answer, resolving a relative FHIRPath bound such as `today()` at the clock.
    /// - Parameter clock: The instant and zone clock-sensitive expressions read.
    /// - Returns: An optional `DateComponents` containing the minimum date allowed.
    ///   They keep the precision of the bound: month and day are `nil` where a bound such as `2026` leaves them out.
    public func minDateValue(at clock: FHIRPathClock) throws -> DateComponents? {
        try dateMinMaxValue(url: SupportedExtensions.minValue, clock: clock)
    }

    /// The maximum value for a date answer, resolving a relative FHIRPath bound such as `today()` at the clock.
    /// - Parameter clock: The instant and zone clock-sensitive expressions read.
    /// - Returns: An optional `DateComponents` containing the maximum date allowed.
    ///   They keep the precision of the bound: month and day are `nil` where a bound such as `2026` leaves them out.
    public func maxDateValue(at clock: FHIRPathClock) throws -> DateComponents? {
        try dateMinMaxValue(url: SupportedExtensions.maxValue, clock: clock)
    }
    
    /// Checks this QuestionnaireItem for an extension matching the given URL and then return it if it exists.
    /// - Parameters:
    ///   - url: A `String` identifying the extension.
    /// - Returns: an optional Extension if it was found.
    private func getExtensionInQuestionnaireItem(url: String) -> Extension? {
        self.`extension`?.first(where: { $0.url.value?.url.absoluteString == url })
    }
    
    private func uniqueExtension(url: String) throws -> Extension? {
        let matches = extensions(for: url)
        guard matches.count <= 1 else {
            throw QuestionnaireItemBoundError.repeatedExtension(url: url, count: matches.count)
        }
        return matches.first
    }

    private func numericMinMaxValue(url: String) throws -> NSNumber? {
        guard let bound = try uniqueExtension(url: url) else {
            return nil
        }
        switch bound.value {
        case .integer(let integer):
            guard let value = integer.value?.integer else {
                throw QuestionnaireItemBoundError.missingValue(url: url)
            }
            return NSNumber(value: value)
        case .decimal(let decimal):
            guard let value = decimal.value?.decimal else {
                throw QuestionnaireItemBoundError.missingValue(url: url)
            }
            let number = NSDecimalNumber(decimal: value)
            guard number != .notANumber else {
                throw QuestionnaireItemBoundError.invalidNumber(url: url)
            }
            return number
        case .quantity(let quantity):
            // Note: this operates on the assumption that the unit used by the min/maxValue quantity is using the same unit as the question itself.
            guard let value = quantity.value?.value?.decimal else {
                throw QuestionnaireItemBoundError.missingValue(url: url)
            }
            let number = NSDecimalNumber(decimal: value)
            guard number != .notANumber else {
                throw QuestionnaireItemBoundError.invalidNumber(url: url)
            }
            return number
        default:
            throw QuestionnaireItemBoundError.unsupportedValue(url: url)
        }
    }
    
    /// The time of day a bound writes, with the nanosecond of the first nine digits of its fraction, as answers are
    /// compared with bounds. The second comes from the text: FHIRModels adds up the digits of a long fraction in 64 bits,
    /// which wraps and can change the whole second of its value.
    private static func clock(writtenBy time: FHIRTime, url: String) throws -> DateComponents {
        let fields = time.description.split(separator: ":")
        let seconds = fields.count == 3 ? fields[2].split(separator: ".", maxSplits: 1) : []
        // The guide admits a leap second only as a whole second.
        guard seconds.first != "60" || seconds.count == 1 else {
            throw QuestionnaireItemBoundError.unsupportedValue(url: url)
        }
        let digits = seconds.dropFirst().first?.prefix(9) ?? ""
        return DateComponents(
            hour: Int(time.hour),
            minute: Int(time.minute),
            second: seconds.first.flatMap { Int($0) },
            nanosecond: Int(digits + String(repeating: "0", count: 9 - digits.count)).flatMap { $0 == 0 ? nil : $0 }
        )
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func dateMinMaxValue(
        url: String,
        clock: FHIRPathClock
    ) throws -> DateComponents? {
        guard let ext = try uniqueExtension(url: url) else {
            return nil
        }
        switch ext.value {
        case .date(let value):
            guard let value = value.value else {
                throw QuestionnaireItemBoundError.missingValue(url: url)
            }
            // A bound keeps the precision it states: 2026-08 is a month, not its first day.
            return value.dateComponents(missingComponentFallback: nil)
        case .time(let value):
            guard let value = value.value else {
                throw QuestionnaireItemBoundError.missingValue(url: url)
            }
            return try Self.clock(writtenBy: value, url: url)
        case .dateTime(let value):
            guard let value = value.value else {
                throw QuestionnaireItemBoundError.missingValue(url: url)
            }
            var components = value.dateComponents(missingDateComponentFallback: nil)
            if let time = value.time {
                let clock = try Self.clock(writtenBy: time, url: url)
                (components.second, components.nanosecond) = (clock.second, clock.nanosecond)
            }
            return components
        case .string(let value):
            guard let expression = value.value?.string else {
                throw QuestionnaireItemBoundError.missingValue(url: url)
            }
            do {
                return try FHIRPathExpression.evaluate(expression: expression, clock: clock, as: DateComponents.self)
            } catch {
                throw QuestionnaireItemBoundError.invalidFHIRPath(url: url, expression: expression, reason: String(describing: error))
            }
        default:
            throw QuestionnaireItemBoundError.unsupportedValue(url: url)
        }
    }
}
