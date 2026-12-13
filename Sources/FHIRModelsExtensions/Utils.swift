//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import ModelsR4


extension FHIRDate {
    /// Creates a `DateComponents` instance with the `year`, `month`, and `day` components populated.
    ///
    /// - parameter fallback: The value that should be used for the `month` and `day` components, if the `FHIRDate` is missing the component.
    @inlinable
    public func dateComponents(missingComponentFallback fallback: Int? = 1) -> DateComponents {
        DateComponents(
            year: self.year,
            month: self.month.map(numericCast) ?? fallback,
            day: self.day.map(numericCast) ?? fallback
        )
    }
}


extension FHIRTime {
    /// The fractional spelling carried by the FHIR value, including any trailing zeros.
    package var fractionalSecondDigits: String? {
        let parts = description.split(separator: ".", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : nil
    }

    /// Creates components for display and editing, retaining the fractional value to nanosecond precision.
    public func dateComponents() -> DateComponents {
        let nanos = fractionalSecondDigits.map { fraction in
            let digits = String(fraction.prefix(9))
            return Int(digits + String(repeating: "0", count: 9 - digits.count)) ?? 0
        }
        let wholeSecond = description.split(separator: ":").last?.split(separator: ".", maxSplits: 1).first
        return DateComponents(
            hour: Int(hour),
            minute: Int(minute),
            second: wholeSecond.flatMap { Int($0) },
            nanosecond: nanos
        )
    }
}


extension DateTime {
    /// Creates a `DateComponents` instance with the `timeZone`, `year`, `month`, `day`, `hour`, `minute`, and `second` components populated.
    ///
    /// - parameter dateFallback: The value that should be used for the `month` and `day` components, if the `FHIRDate` is missing the component.
    @inlinable
    public func dateComponents(missingDateComponentFallback dateFallback: Int? = 1) -> DateComponents {
        var components = self.date.dateComponents(missingComponentFallback: dateFallback)
        if let timeComps = self.time?.dateComponents() {
            components.hour = timeComps.hour
            components.minute = timeComps.minute
            components.second = timeComps.second
            components.nanosecond = timeComps.nanosecond
        }
        // The parsed offset: an offset string such as `+09:00` is not a zone identifier.
        if self.time != nil {
            components.timeZone = self.timeZone
        }
        return components
    }
}
