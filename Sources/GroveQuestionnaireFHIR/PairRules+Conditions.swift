//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation

// swiftlint:disable file_types_order


/// A FHIR `date`, `dateTime` or `time` value with the precision its text states.
@available(iOS 18, macOS 15, watchOS 11, *)
struct PairTemporal: Equatable {
    private enum Family: Equatable {
        case date, civilDateTime, instant, time
    }

    private struct Clock {
        let minuteSeconds: Int
        let second: Int
        let fraction: String
    }

    private let family: Family
    private let start: Decimal
    private let end: Decimal

    /// `YYYY`, `YYYY-MM` or `YYYY-MM-DD`.
    static func date(_ text: String) -> Self? {
        date(text, family: .date)
    }

    private static func date(_ text: String, family: Family) -> Self? {
        guard let values = dateParts(text) else {
            return nil
        }
        let year = values[0]
        let month = values.count > 1 ? values[1] : 1
        let start = daysBeforeDate(year: year, month: month, day: values.count == 3 ? values[2] : 1)
        let end: Int
        switch values.count {
        case 1:
            end = daysBeforeDate(year: year + 1, month: 1, day: 1)
        case 2:
            end = daysBeforeDate(year: month == 12 ? year + 1 : year, month: month == 12 ? 1 : month + 1, day: 1)
        default:
            end = start + 1
        }
        return Self(family: family, start: Decimal(start * 86_400), end: Decimal(end * 86_400))
    }

    private static func dateParts(_ text: String) -> [Int]? { // swiftlint:disable:this discouraged_optional_collection
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count),
              parts[0].count == 4,
              parts.dropFirst().allSatisfy({ $0.count == 2 }),
              let values = digits(parts),
              isValidDate(values) else {
            return nil
        }
        return values
    }

    /// A partial date, or a full date with a time of day and a time zone.
    static func dateTime(_ text: String) -> Self? {
        guard let separator = text.firstIndex(of: "T") else {
            return date(text, family: .civilDateTime)
        }
        guard let day = dateParts(String(text[..<separator])), day.count == 3 else {
            return nil
        }
        let rest = text[text.index(after: separator)...]
        guard let zoneStart = rest.firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }),
              let clock = clockParts(String(rest[..<zoneStart])),
              let offset = offset(String(rest[zoneStart...])) else {
            return nil
        }
        let days = daysBeforeDate(year: day[0], month: day[1], day: day[2])
        return interval(family: .instant, clock: clock, daySeconds: days * 86_400, offset: offset)
    }

    /// `hh:mm:ss` with optional fractional seconds.
    static func time(_ text: String) -> Self? {
        guard let clock = clockParts(text) else {
            return nil
        }
        return interval(family: .time, clock: clock)
    }

    private static func clockParts(_ text: String) -> Clock? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, parts[0].count == 2, parts[1].count == 2,
              let clock = digits([parts[0], parts[1]]), clock[0] < 24, clock[1] < 60,
              let seconds = fractionalSeconds(parts[2]) else {
            return nil
        }
        return Clock(minuteSeconds: clock[0] * 3_600 + clock[1] * 60, second: seconds.whole, fraction: seconds.fraction)
    }

    private static func interval(family: Family, clock: Clock, daySeconds: Int = 0, offset: Int = 0) -> Self {
        let second = roundedSeconds(clock.second, fraction: clock.fraction)
        let parts = second.description.split(separator: ".", maxSplits: 1)
        let whole = daySeconds + clock.minuteSeconds + (Int(parts[0]) ?? 0)
        let localStart = roundedSeconds(whole, fraction: parts.count == 2 ? String(parts[1]) : "")
        let start = roundedToGuidePrecision(localStart - Decimal(offset))
        // The signed guide represents a leap second as a zero-width boundary before the next regular second.
        let width = clock.second == 60 ? 0 : Decimal(sign: .plus, exponent: -clock.fraction.count, significand: 1)
        return Self(family: family, start: start, end: roundedToGuidePrecision(start + width))
    }

    /// Round the original digits before Decimal arithmetic can discard digits below its mantissa.
    private static func roundedSeconds(_ whole: Int, fraction: String) -> Decimal {
        guard !fraction.isEmpty else {
            return Decimal(whole)
        }
        let zero = UInt8(ascii: "0")
        let five = UInt8(ascii: "5")
        let prefix = String(whole)
        let digits = fraction.utf8
        let places = whole == 0 ? 28 + digits.prefix(while: { $0 == zero }).count : 28 - prefix.count
        let kept = digits.prefix(places)
        let spelling = prefix + "." + String(decoding: kept, as: UTF8.self)
        var rounded = Decimal(string: spelling, locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(whole)
        let discarded = digits.dropFirst(places)
        if let first = discarded.first {
            let lastIsOdd = kept.last?.isMultiple(of: 2) == false
            let pastHalfway = discarded.dropFirst().contains { $0 != zero }
            if first > five || (first == five && (lastIsOdd || pastHalfway)) {
                rounded += Decimal(sign: .plus, exponent: -places, significand: 1)
            }
        }
        return rounded
    }

    /// The guide uses Python Decimal's 28 significant digits and half-even rounding for interval arithmetic.
    private static func roundedToGuidePrecision(_ value: Decimal) -> Decimal {
        guard value != 0 else {
            return value
        }
        let magnitude = value < 0 ? -value : value
        var digits = 0
        var boundary: Decimal = 1
        if magnitude >= 1 {
            while magnitude >= boundary {
                boundary *= 10
                digits += 1
            }
        } else {
            while magnitude < boundary / 10 {
                boundary /= 10
                digits -= 1
            }
        }
        var input = value
        var result = Decimal()
        NSDecimalRound(&result, &input, 28 - digits, .bankers)
        return result
    }

    private static func digits(_ parts: [String]) -> [Int]? { // swiftlint:disable:this discouraged_optional_collection
        let values = parts.compactMap { part in part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil }
        return values.count == parts.count ? values : nil
    }

    private static func fractionalSeconds(_ text: String) -> (whole: Int, fraction: String)? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard (1...2).contains(parts.count), parts[0].count == 2,
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let whole = Int(parts[0]), whole <= 60, whole != 60 || parts.count == 1 else {
            return nil
        }
        return (whole, parts.dropFirst().first ?? "")
    }

    private static func offset(_ text: String) -> Int? {
        if text == "Z" {
            return 0
        }
        let sign = text.first == "-" ? -1 : 1
        let parts = text.dropFirst().split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard text.first == "+" || text.first == "-", parts.count == 2, parts.allSatisfy({ $0.count == 2 }),
              let values = digits(parts), values[1] < 60, values[0] * 60 + values[1] <= 14 * 60 else {
            return nil
        }
        return sign * (values[0] * 3_600 + values[1] * 60)
    }

    private static func isValidDate(_ values: [Int]) -> Bool {
        guard values[0] >= 1 else {
            return false
        }
        guard values.count > 1 else {
            return true
        }
        guard (1...12).contains(values[1]) else {
            return false
        }
        guard values.count > 2 else {
            return true
        }
        let leap = values[0].isMultiple(of: 4) && (!values[0].isMultiple(of: 100) || values[0].isMultiple(of: 400))
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        return (1...lengths[values[1] - 1]).contains(values[2])
    }

    /// Days from 0001-01-01 in the proleptic Gregorian calendar.
    private static func daysBeforeDate(year: Int, month: Int, day: Int) -> Int {
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 306
    }

    /// Equal intervals compare equal. Overlapping intervals of different precision cannot be ordered.
    func compare(to other: Self) -> ComparisonResult? {
        guard family == other.family else {
            return nil
        }
        if start == other.start, end == other.end {
            return .orderedSame
        }
        if end <= other.start {
            return .orderedAscending
        }
        return other.end <= start ? .orderedDescending : nil
    }
}


/// An answer or enableWhen value, read by its FHIR type, as enableWhen compares it.
@available(iOS 18, macOS 15, watchOS 11, *)
enum PairCondition {
    case boolean(Bool)
    case integer(Decimal)
    case decimal(Decimal)
    case string(String)
    case uri(String)
    case coding(system: String?, code: String?)
    case quantity(Quantity)
    case temporal(PairTemporal)
    case reference(String?)
    /// A value enableWhen does not compare, such as an attachment.
    case other

    struct Quantity {
        private struct CodedUnit: Equatable {
            let system: String
            let code: String

            static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.system.utf8.elementsEqual(rhs.system.utf8) && lhs.code.utf8.elementsEqual(rhs.code.utf8)
            }
        }

        let value: Decimal?
        let system: String?
        let code: String?
        let unit: String?

        private var codedUnit: CodedUnit? {
            guard let system, !system.isEmpty, let code, !code.isEmpty else {
                return nil
            }
            return CodedUnit(system: system, code: code)
        }

        /// Equality compares stated values and unit identity. Uncoded quantities can have matching unit labels.
        func equals(_ other: Self) -> Bool {
            guard let value, let otherValue = other.value, value == otherValue else {
                return false
            }
            if let codedUnit, let otherUnit = other.codedUnit {
                return codedUnit == otherUnit
            }
            guard system == nil, code == nil, other.system == nil, other.code == nil else {
                return false
            }
            return PairCondition.sameText(unit, other.unit)
        }

        /// Ordering requires the same complete coded unit. The guide compares the stated numeric values.
        func order(comparedTo threshold: Self) -> ComparisonResult? {
            guard let codedUnit, codedUnit == threshold.codedUnit, let value, let thresholdValue = threshold.value else {
                return nil
            }
            return PairCondition.order(value, thresholdValue)
        }
    }

    /// Reads a `value[x]` or `answer[x]` element by the type its key names.
    init?(key: String, value: Any) { // swiftlint:disable:this cyclomatic_complexity
        let type = key.hasPrefix("value") ? key.dropFirst("value".count) : key.dropFirst("answer".count)
        switch type {
        case "Boolean":
            guard let value = PairRules.boolean(value) else {
                return nil
            }
            self = .boolean(value)
        case "Decimal", "Integer":
            guard let value = PairRules.decimal(value) else {
                return nil
            }
            self = type == "Integer" ? .integer(value) : .decimal(value)
        case "String", "Uri":
            guard let value = value as? String else {
                return nil
            }
            self = type == "Uri" ? .uri(value) : .string(value)
        case "Date", "DateTime", "Time":
            guard let text = value as? String else {
                return nil
            }
            let temporal = switch type {
            case "Date": PairTemporal.date(text)
            case "DateTime": PairTemporal.dateTime(text)
            default: PairTemporal.time(text)
            }
            guard let temporal else {
                return nil
            }
            self = .temporal(temporal)
        case "Coding":
            guard let coding = value as? FHIRJSONObject else {
                return nil
            }
            self = .coding(system: coding["system"] as? String, code: coding["code"] as? String)
        case "Quantity":
            guard let quantity = value as? FHIRJSONObject else {
                return nil
            }
            self = .quantity(Quantity(
                value: PairRules.decimal(quantity["value"]),
                system: quantity["system"] as? String,
                code: quantity["code"] as? String,
                unit: quantity["unit"] as? String
            ))
        case "Reference":
            self = .reference((value as? FHIRJSONObject)?["reference"] as? String)
        default:
            self = .other
        }
    }

    static func order<Value: Comparable>(_ left: Value, _ right: Value) -> ComparisonResult {
        left < right ? .orderedAscending : left > right ? .orderedDescending : .orderedSame
    }

    private static func sameText(_ left: String?, _ right: String?) -> Bool {
        switch (left, right) {
        case (nil, nil): true
        case let (left?, right?): left.utf8.elementsEqual(right.utf8)
        default: false
        }
    }

    /// The outcome of one enableWhen operator over the answers; `nil` when it is unknown.
    ///
    /// `!=` holds when no answer equals the value, so also without an answer; every other operator holds when
    /// at least one answer satisfies it.
    static func test(_ operation: String, expected: Self, answers: [Self]) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        switch operation {
        case "exists":
            guard case .boolean(let value) = expected else {
                return nil
            }
            return answers.isEmpty != value
        case "=":
            return any(answers.map { $0.equals(expected) })
        case "!=":
            return any(answers.map { $0.equals(expected) }).map { !$0 }
        case ">", "<", ">=", "<=":
            return any(answers.map { $0.satisfies(operation, expected) })
        default:
            return nil
        }
    }

    /// True if any outcome is true, unknown if none is true and any is unknown, and false otherwise.
    static func any(_ outcomes: [Bool?]) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        outcomes.contains(true) ? true : outcomes.contains(nil) ? nil : false
    }

    /// False if any outcome is false, unknown if none is false and any is unknown, and true otherwise.
    static func all(_ outcomes: [Bool?]) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        outcomes.contains(false) ? false : outcomes.contains(nil) ? nil : true
    }

    /// Whether the answer equals the enableWhen value; `nil` when equality is unknown, including mismatched FHIR types.
    func equals(_ expected: Self) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        switch (self, expected) {
        case let (.boolean(answer), .boolean(value)):
            return answer == value
        case let (.string(answer), .string(value)), let (.uri(answer), .uri(value)):
            // Strings are equal when their characters are, without Unicode normalization.
            return answer.utf8.elementsEqual(value.utf8)
        case let (.coding(system, code), .coding(expectedSystem, expectedCode)):
            guard let code, let expectedCode else {
                return false
            }
            return code.utf8.elementsEqual(expectedCode.utf8) && Self.sameText(system, expectedSystem)
        case let (.reference(answer), .reference(value)):
            return answer != nil && answer == value
        case let (.quantity(answer), .quantity(value)):
            return answer.equals(value)
        default:
            return order(comparedTo: expected).map { $0 == .orderedSame }
        }
    }

    private func order(comparedTo expected: Self) -> ComparisonResult? {
        switch (self, expected) {
        case let (.integer(answer), .integer(value)), let (.decimal(answer), .decimal(value)):
            Self.order(answer, value)
        case let (.temporal(answer), .temporal(value)):
            answer.compare(to: value)
        case let (.quantity(answer), .quantity(threshold)):
            answer.order(comparedTo: threshold)
        default:
            nil
        }
    }

    /// Whether the answer satisfies an ordered operator; `nil` when its order is unknown.
    private func satisfies(_ operation: String, _ expected: Self) -> Bool? { // swiftlint:disable:this discouraged_optional_boolean
        guard let result = order(comparedTo: expected) else {
            return nil
        }
        switch operation {
        case ">": return result == .orderedDescending
        case "<": return result == .orderedAscending
        case ">=": return result != .orderedAscending
        default: return result != .orderedDescending
        }
    }
}
