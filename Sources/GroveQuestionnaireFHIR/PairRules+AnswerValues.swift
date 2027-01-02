//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import CoreFoundation
import Foundation
import GroveQuestionnaire


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairRules {
    static func expressionString(from extensionObject: FHIRJSONObject) -> String? {
        guard let expression = extensionObject["valueExpression"] as? FHIRJSONObject else {
            return nil
        }
        return expression["expression"] as? String
    }

    static func answerValue(_ answer: FHIRJSONObject) -> (key: String, value: Any)? {
        let values = answer.filter { key, _ in
            key.hasPrefix("value") && answerTypes.values.contains { $0.contains(key) }
        }
        guard values.count == 1, let value = values.first else {
            return nil
        }
        return value
    }

    /// Warns about every enableWhen `answerCoding` and every `answerOption` coding without a system.
    ///
    /// A coding without a system matches only an answer coding without a system, so such a condition
    /// or option rarely means what its author intended.
    static func validateCodingSystems(_ items: [FHIRJSONObject], path: String, issues: inout [ValidationIssue]) {
        for (index, item) in items.enumerated() {
            let itemPath = "\(path)[\(index)]"
            for (conditionIndex, condition) in (item["enableWhen"] as? [FHIRJSONObject] ?? []).enumerated() {
                if let coding = condition["answerCoding"] as? FHIRJSONObject, coding["system"] == nil {
                    issues.append(.init(
                        severity: .warning,
                        code: .codingSystem,
                        path: "\(itemPath).enableWhen[\(conditionIndex)].answerCoding",
                        message: "The enableWhen coding has no system, so it matches only answers without a system."
                    ))
                }
            }
            for (optionIndex, option) in (item["answerOption"] as? [FHIRJSONObject] ?? []).enumerated() {
                if let coding = option["valueCoding"] as? FHIRJSONObject, coding["system"] == nil {
                    issues.append(.init(
                        severity: .warning,
                        code: .codingSystem,
                        path: "\(itemPath).answerOption[\(optionIndex)].valueCoding",
                        message: "The answer option coding has no system, so only enableWhen codings without a system match it."
                    ))
                }
            }
            validateCodingSystems(item["item"] as? [FHIRJSONObject] ?? [], path: "\(itemPath).item", issues: &issues)
        }
    }

    static func questionnaireAnswerValues(_ response: FHIRJSONObject) -> [ExactText: [Any]] {
        var values: [ExactText: [Any]] = [:]
        collectResponseValues(
            response["item"] as? [FHIRJSONObject] ?? [],
            into: &values
        )
        return values
    }

    static func collectResponseValues(
        _ items: [FHIRJSONObject],
        into values: inout [ExactText: [Any]]
    ) {
        for item in items {
            let linkID = ExactText(item["linkId"] as? String ?? "")
            if values[linkID] == nil {
                values[linkID] = []
            }
            for answer in item["answer"] as? [FHIRJSONObject] ?? [] {
                if let value = answerValue(answer)?.value {
                    values[linkID, default: []].append(value)
                }
                collectResponseValues(
                    answer["item"] as? [FHIRJSONObject] ?? [],
                    into: &values
                )
            }
            collectResponseValues(item["item"] as? [FHIRJSONObject] ?? [], into: &values)
        }
    }

    static func valuesEqual(_ left: Any, _ right: Any) -> Bool {
        if let leftQuantity = comparableQuantity(left),
           let rightQuantity = comparableQuantity(right) {
            return leftQuantity == rightQuantity
        }
        if let leftCoding = codingKey(left),
           let rightCoding = codingKey(right) {
            return leftCoding == rightCoding
        }
        if let leftDecimal = decimal(left), let rightDecimal = decimal(right) {
            return leftDecimal == rightDecimal
        }
        if let left = left as? String, let right = right as? String {
            return left == right
        }
        if let left = boolean(left), let right = boolean(right) {
            return left == right
        }
        guard JSONSerialization.isValidJSONObject(["value": left]),
              JSONSerialization.isValidJSONObject(["value": right]) else {
            return false
        }
        do {
            let leftData = try JSONSerialization.data(withJSONObject: ["value": left], options: [.sortedKeys])
            let rightData = try JSONSerialization.data(withJSONObject: ["value": right], options: [.sortedKeys])
            return leftData == rightData
        } catch {
            return false
        }
    }

    // Tri-state: nil means the answers cannot be ordered within their type or units.
    // swiftlint:disable:next discouraged_optional_boolean
    static func lessThanOrEqual(_ left: Any, _ right: Any, valueKey: String) -> Bool? {
        switch valueKey {
        case "valueDateTime":
            guard let left = left as? String, let right = right as? String else {
                return nil
            }
            return EnablementTemporal.compareDateTimeBounds(left, right).map { $0 != .orderedDescending }
        case "valueDate", "valueTime":
            guard case .temporal(let left, _)? = EnablementValue(key: valueKey, value: left),
                  case .temporal(let right, _)? = EnablementValue(key: valueKey, value: right) else {
                return nil
            }
            return left.compareAsBound(to: right).map { $0 != .orderedDescending }
        default:
            break
        }
        if let left = decimal(left), let right = decimal(right) {
            return left <= right
        }
        if let left = comparableQuantity(left), let right = comparableQuantity(right) {
            guard left.system == right.system, left.code == right.code else {
                return nil
            }
            return left.value <= right.value
        }
        return nil
    }

    // Tri-state: nil means the JSON value is not a FHIR boolean.
    // swiftlint:disable:next discouraged_optional_boolean
    static func boolean(_ value: Any?) -> Bool? {
        // The numbers 0 and 1 would convert to a boolean.
        guard !(value is NSDecimalNumber) else {
            return nil
        }
        guard let number = value as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return value as? Bool
        }
        return number.boolValue
    }

    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            return value as? Int
        }
        let decimal = Decimal(string: number.stringValue, locale: Locale(identifier: "en_US_POSIX"))
        let integer = number.intValue
        guard decimal == Decimal(integer) else {
            return nil
        }
        return integer
    }

    /// The value of a JSON number; `nil` for any other JSON value, a numeric string included.
    ///
    /// JSON parsing reads a number with up to 17 significant digits into the nearest `Double`, whose
    /// `stringValue` can carry rounding digits (`79.9` reads as `79.90000000000001`), so such a number is
    /// read back through its shortest digits. These are the written digits for up to 15 significant digits,
    /// and can differ from them for 16 or 17. A number with more digits parses into an exact `NSDecimalNumber`.
    static func decimal(_ value: Any?) -> Decimal? {
        if let number = value as? NSDecimalNumber {
            return number.decimalValue
        }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return nil
            }
            let digits = number.stringValue
            if digits.contains(where: { $0 == "." || $0 == "e" || $0 == "E" }) {
                return Decimal(shortestDigitsOf: number.doubleValue)
            }
            return Decimal(string: digits, locale: Locale(identifier: "en_US_POSIX"))
        }
        return nil
    }

    static func decimalPlaces(_ value: Any) -> Int? {
        guard let decimal = decimal(value) else {
            return nil
        }
        let string = NSDecimalNumber(decimal: decimal).stringValue
        guard let separator = string.firstIndex(of: ".") else {
            return 0
        }
        return string.distance(from: string.index(after: separator), to: string.endIndex)
    }

    static func codingKey(_ value: Any) -> CodingIdentity? {
        guard let coding = value as? FHIRJSONObject,
              let code = coding["code"] as? String,
              !code.isEmpty else {
            return nil
        }
        return CodingIdentity(system: coding["system"] as? String, code: code)
    }

    static func comparableQuantity(_ value: Any) -> QuantityIdentity? {
        guard let quantity = value as? FHIRJSONObject,
              let value = decimal(quantity["value"]),
              let system = quantity["system"] as? String,
              let code = quantity["code"] as? String else {
            return nil
        }
        return QuantityIdentity(value: value, system: system, code: code)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairRules {
    /// The inline options of an item, indexed once by the value each states, so that each answer finds the first option
    /// equal to it, by ``valuesEqual(_:_:)``, without comparing it with every option.
    struct InlineOptions {
        /// A value as ``valuesEqual(_:_:)`` compares it, for the values it compares by one property: a coding by its system and
        /// code, a number by its value, and text.
        private enum Key: Hashable {
            case coding(system: String?, code: String)
            case number(String)
            case text(String)
        }

        private let options: [(option: FHIRJSONObject, value: Any)]
        /// The position of the first option with each key.
        private let first: [Key: Int]
        /// The positions of the options whose value has no key, which an answer is compared with one by one.
        private let unkeyed: [Int]
        /// Whether the item lists inline answer options, also ones without a value.
        let isDeclared: Bool

        init(_ item: FHIRJSONObject) {
            let declared = item["answerOption"] as? [FHIRJSONObject] ?? []
            let options = declared.compactMap { option in
                extensionValue(option).map { (option: option, value: $0.value) }
            }
            var first: [Key: Int] = [:]
            var unkeyed: [Int] = []
            for (position, option) in options.enumerated() {
                if let key = Self.key(option.value) {
                    if first[key] == nil {
                        first[key] = position
                    }
                } else {
                    unkeyed.append(position)
                }
            }
            self.options = options
            self.first = first
            self.unkeyed = unkeyed
            self.isDeclared = !declared.isEmpty
        }

        /// The key of a value that ``valuesEqual(_:_:)`` compares by one property, tried in its order; a quantity has none.
        private static func key(_ value: Any) -> Key? {
            if comparableQuantity(value) != nil {
                return nil
            }
            if let coding = codingKey(value) {
                return .coding(system: coding.system, code: coding.code)
            }
            if let number = decimal(value) {
                return .number(NSDecimalNumber(decimal: number).stringValue)
            }
            return (value as? String).map(Key.text)
        }

        /// The first option whose value equals `value`.
        func selected(_ value: Any) -> FHIRJSONObject? {
            guard let key = Self.key(value) else {
                return options.first { valuesEqual(value, $0.value) }?.option
            }
            let keyed = first[key]
            let earlier = unkeyed.first { position in
                position < (keyed ?? options.count) && valuesEqual(value, options[position].value)
            }
            return (earlier ?? keyed).map { options[$0].option }
        }
    }
}
