//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Testing

@testable import GroveFHIRContract

struct PinnedTimezoneRulesTests {
    private func second(_ year: Int64, _ month: Int64, _ day: Int64, _ hour: Int64 = 0, _ minute: Int64 = 0) -> Int64 {
        ExchangeInstant.days(fromYear: year, month: month, day: day) * 86_400 + hour * 3600 + minute * 60
    }

    @Test
    func exactSpringGapAndFallOverlap() {
        let spring = second(2026, 3, 8, 10)
        let fall = second(2026, 11, 1, 9)
        for name in ["America/Los_Angeles", "US/Pacific"] {
            #expect(PinnedTimezoneRules.offset(zone: name, utcSecond: spring - 1) == .seconds(-28_800))
            #expect(PinnedTimezoneRules.offset(zone: name, utcSecond: spring) == .seconds(-25_200))
            #expect(PinnedTimezoneRules.offset(zone: name, utcSecond: fall - 1) == .seconds(-25_200))
            #expect(PinnedTimezoneRules.offset(zone: name, utcSecond: fall) == .seconds(-28_800))
        }
        #expect(PinnedTimezoneRules.agreement(zone: "America/Los_Angeles", utcSecond: spring, writtenOffsetMinutes: -480)
            == .mismatch(expectedSeconds: -25_200))
        #expect(PinnedTimezoneRules.agreement(zone: "America/Los_Angeles", utcSecond: fall, writtenOffsetMinutes: -480) == .matches)
    }

    @Test
    func historicalNonMinuteOffsetsRemainExact() {
        let transition = second(1911, 3, 10, 23, 50) + 39
        #expect(PinnedTimezoneRules.offset(zone: "Europe/Paris", utcSecond: transition - 1) == .seconds(561))
        #expect(PinnedTimezoneRules.offset(zone: "Europe/Paris", utcSecond: transition) == .seconds(0))
        #expect(PinnedTimezoneRules.offset(zone: "Europe/Paris", utcSecond: second(2, 1, 1)) == .seconds(561))
        #expect(PinnedTimezoneRules.agreement(zone: "Europe/Paris", utcSecond: transition - 1, writtenOffsetMinutes: 9)
            == .mismatch(expectedSeconds: 561))
        #expect(PinnedTimezoneRules.agreement(zone: "Europe/Paris", utcSecond: transition, writtenOffsetMinutes: 0) == .matches)
    }

    @Test
    func futureRecurrenceIncludesSouthernHemisphereAndNegativeDST() {
        let summer = second(2050, 7, 15)
        let winter = second(2050, 1, 15)
        #expect(PinnedTimezoneRules.offset(zone: "America/Los_Angeles", utcSecond: summer) == .seconds(-25_200))
        #expect(PinnedTimezoneRules.offset(zone: "Australia/Lord_Howe", utcSecond: winter) == .seconds(39_600))
        #expect(PinnedTimezoneRules.offset(zone: "Australia/Lord_Howe", utcSecond: summer) == .seconds(37_800))
        #expect(PinnedTimezoneRules.offset(zone: "Europe/Dublin", utcSecond: winter) == .seconds(0))
        #expect(PinnedTimezoneRules.offset(zone: "Europe/Dublin", utcSecond: summer) == .seconds(3600))
        #expect(PinnedTimezoneRules.offset(zone: "Asia/Kathmandu", utcSecond: summer) == .seconds(20_700))
    }

    @Test
    func exactNameAndUnsupportedRange() {
        #expect(PinnedTimezoneRules.edition == "2026f")
        #expect(PinnedTimezoneRules.membership(zone: "US/Pacific") == .known)
        #expect(PinnedTimezoneRules.membership(zone: "Asia/Kathmandu") == .unknown)
        #expect(PinnedTimezoneRules.offset(zone: "Etc/UTC", utcSecond: 0) == .seconds(0))
        #expect(PinnedTimezoneRules.offset(zone: "america/Los_Angeles", utcSecond: 0) == .unknownZone)
        #expect(PinnedTimezoneRules.offset(zone: "Asia/Kathmandu", utcSecond: 0) == .unknownZone)
        #expect(PinnedTimezoneRules.offset(zone: "US/Pacific\n", utcSecond: 0) == .unknownZone)
        #expect(PinnedTimezoneRules.offset(zone: "Etc/UTC", utcSecond: Int64.min) == .indeterminate)
        #expect(PinnedTimezoneRules.offset(zone: "Etc/UTC", utcSecond: Int64.max) == .indeterminate)
    }
}
