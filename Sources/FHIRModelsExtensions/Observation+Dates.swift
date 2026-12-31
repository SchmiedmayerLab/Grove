//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

public import Foundation
public import ModelsR4


extension Observation {
    /// Sets the `Observation`'s effective date.
    public mutating func setEffective(startDate: Date, endDate: Date, timeZone: TimeZone) throws {
        // Preserve each endpoint's offset through the repeated DST hour.
        let startZone = timeZone.fixedOffset(at: startDate)
        if startDate == endDate {
            effective = .dateTime(FHIRPrimitive(try DateTime(date: startDate, timeZone: startZone).withASCIISeconds()))
        } else {
            let endZone = timeZone.fixedOffset(at: endDate)
            effective = .period(Period(
                end: FHIRPrimitive(try DateTime(date: endDate, timeZone: endZone).withASCIISeconds()),
                start: FHIRPrimitive(try DateTime(date: startDate, timeZone: startZone).withASCIISeconds())
            ))
        }
    }
    
    /// Sets the `Observation`'s issued date.
    public mutating func setIssued(on date: Date) throws {
        issued = FHIRPrimitive(try Instant(date: date, timeZone: TimeZone.current.fixedOffset(at: date)).withASCIISeconds())
    }
}
