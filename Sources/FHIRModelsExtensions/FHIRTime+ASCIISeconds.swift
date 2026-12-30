//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
package import ModelsR4


// FHIRModels writes the seconds of a time with a `NumberFormatter` in the device's locale, unless the time was read from
// text. In regions with digits of their own, such as `ar_SA`, `fa_IR` and `my_MM`, a time built from numbers or from a
// `Date` is therefore written as `08:00:٠٥`, which isn't valid FHIR and can't be read back.

extension FHIRTime {
    /// The same time with its seconds kept as ASCII text, so that every region writes `08:00:05`.
    ///
    /// Use this for every time that isn't read from text. The seconds keep the 15 fraction digits FHIRModels writes.
    package func withASCIISeconds() -> FHIRTime {
        var exact = second
        var seconds = Decimal()
        NSDecimalRound(&seconds, &exact, 15, .bankers)
        // Neither `String(format:)` nor `Decimal.description` uses the device's locale.
        let text = String(format: "%02d:%02d:", hour, minute) + (seconds < 10 ? "0" : "") + seconds.description
        // Only negative seconds can't be read back; no valid time has them.
        return (try? FHIRTime(text)) ?? self
    }
}


extension DateTime {
    /// The same date and time with its seconds kept as ASCII text; see `FHIRTime.withASCIISeconds()`.
    package func withASCIISeconds() -> DateTime {
        var dateTime = self
        dateTime.time = time?.withASCIISeconds()
        return dateTime
    }
}


extension Instant {
    /// The same instant with its seconds kept as ASCII text; see `FHIRTime.withASCIISeconds()`.
    package func withASCIISeconds() -> Instant {
        var instant = self
        instant.time = time.withASCIISeconds()
        return instant
    }
}
