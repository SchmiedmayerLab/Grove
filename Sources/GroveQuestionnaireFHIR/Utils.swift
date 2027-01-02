//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
import GroveQuestionnaire
import ModelsR4


extension Decimal {
    /// The `Double` nearest to the decimal.
    ///
    /// `NSDecimalNumber.doubleValue` is not correctly rounded: it turns `36.52` into
    /// `36.519999999999996`, which then differs from the `36.52` a participant types.
    var doubleValue: Double {
        Double(description) ?? NSDecimalNumber(decimal: self).doubleValue
    }
}


extension Double {
    /// The FHIR decimal with the shortest digits that convert back to the value.
    ///
    /// `asFHIRDecimalPrimitive()` expands the binary value, so a typed `36.52` would be exported as
    /// `36.52000000000000512` and no longer equal an `answerDecimal` of `36.52`.
    var shortestFHIRDecimal: FHIRPrimitive<FHIRDecimal> {
        FHIRPrimitive(FHIRDecimal(Decimal(shortestDigitsOf: self) ?? Decimal(self)))
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Quantity {
    /// A `Quantity` of `value` in `unit`.
    init(_ unit: RecordedQuantityUnit, value: FHIRPrimitive<FHIRDecimal>) {
        self.init(
            code: unit.code?.asFHIRStringPrimitive(),
            system: unit.system?.asFHIRURIPrimitive(),
            unit: unit.text?.asFHIRStringPrimitive(),
            value: value
        )
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRTime {
    /// The seconds as written, or `nil` for a time not read from text or whose seconds were set since: FHIRModels writes
    /// the text it read until the seconds change, as its description shows.
    private var writtenSeconds: String? {
        guard let written = originalSecondsString, description == String(format: "%02d:%02d:", hour, minute) + written else {
            return nil
        }
        return written
    }

    /// The whole seconds of the time, from the text as written if it still is: FHIRModels adds up the digits of a long
    /// fraction in 64 bits, which wraps and changes the whole second of its value.
    var wholeSeconds: Int {
        if let written = writtenSeconds, let whole = Int(written.prefix { $0 != "." }) {
            return whole
        }
        var seconds = second
        var whole = Decimal()
        NSDecimalRound(&whole, &seconds, 0, .down)
        return NSDecimalNumber(decimal: whole).intValue
    }

    /// The digits after the decimal point of the second as written, or those of the value for a time not read from text
    /// or whose seconds were set since.
    var secondFraction: String {
        let seconds = writtenSeconds ?? "\(second)"
        return seconds.firstIndex(of: ".").map { String(seconds[seconds.index(after: $0)...]) } ?? ""
    }

    /// The time of day of `components`, with the digits after the second's decimal point as written, or else those of
    /// the nanosecond.
    init(timeOf components: DateComponents, secondFraction: String = "") throws {
        let clock = [components.hour, components.minute, components.second]
            .map { String(repeating: "0", count: max(0, 2 - String($0 ?? 0).count)) + String($0 ?? 0) }
            .joined(separator: ":")
        let fraction = components.fractionDigits(writtenAs: secondFraction)
        guard components.admitsSecondFraction(fraction) else {
            throw FHIRResponseConversionError("The fraction '\(fraction)' of the second \(clock) cannot be written")
        }
        try self.init(fraction.isEmpty ? clock : "\(clock).\(fraction)")
    }
}
