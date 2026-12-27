//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation


extension Decimal {
    /// The decimal with the shortest digits that convert back to `value`.
    ///
    /// A number typed into a form or read from JSON becomes the nearest `Double`, and its shortest
    /// round-trip digits are the digits that were given, up to 15 significant digits.
    /// `Decimal(value)` instead expands the binary value, so `36.52` becomes `36.52000000000000512`.
    ///
    /// `nil` for a value that is not finite or lies outside the range of `Decimal`.
    package init?<Number: Numeric & LosslessStringConvertible>(shortestDigitsOf value: Number) {
        let locale = Locale(identifier: "en_US_POSIX")
        let spelling = String(value)
        if let decimal = Decimal(string: spelling, locale: locale), decimal.isFinite {
            self = decimal
            return
        }
        // A large exponent can still fit when the significand carries some of its zeros.
        let parts = spelling.split(separator: "e")
        guard parts.count == 2, let exponent = Int(parts[1]) else {
            return nil
        }
        let sign = spelling.hasPrefix("-") ? "-" : ""
        let mantissa = parts[0].dropFirst(sign.count).split(separator: ".")
        let digits = mantissa.joined()
        let point = mantissa[0].count + exponent
        guard point >= digits.count,
              let decimal = Decimal(
                string: sign + digits + String(repeating: "0", count: point - digits.count),
                locale: locale
              ),
              Number(decimal.description) == value else {
            return nil
        }
        self = decimal
    }
}
