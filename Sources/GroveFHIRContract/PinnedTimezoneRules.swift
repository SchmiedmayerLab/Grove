//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Exact seconds east of UTC from the pinned Grove IANA catalog. No host timezone lookup is involved.
package enum PinnedTimezoneRules {
    package enum Membership: Equatable, Sendable {
        case known
        case unknown
        case indeterminate
    }

    package enum Offset: Equatable, Sendable {
        case seconds(Int)
        case unknownZone
        case indeterminate
    }

    package enum Agreement: Equatable, Sendable {
        case matches
        case mismatch(expectedSeconds: Int)
        case unknownZone
        case indeterminate
    }

    private static let database = Database()

    package static var edition: String { GeneratedTimezoneRules.edition }

    /// Exact catalog membership. A missing rule database cannot establish membership.
    package static func membership(zone: String) -> Membership {
        guard let database else {
            return .indeterminate
        }
        return database.index(for: zone) == nil ? .unknown : .known
    }

    /// The input is an exact floor UTC second since 1970, including negative instants.
    package static func offset(zone: String, utcSecond: Int64) -> Offset {
        guard let database else {
            return .indeterminate
        }
        guard let index = database.index(for: zone) else {
            return .unknownZone
        }
        guard (-62_135_596_800...253_402_300_799).contains(utcSecond) else {
            return .indeterminate
        }
        return .seconds(database.offset(for: index, at: utcSecond))
    }

    /// Compare a FHIR whole-minute offset with the exact signed timezone offset, including historical seconds.
    package static func agreement(zone: String, utcSecond: Int64, writtenOffsetMinutes: Int) -> Agreement {
        guard (-840...840).contains(writtenOffsetMinutes) else {
            return .indeterminate
        }
        switch offset(zone: zone, utcSecond: utcSecond) {
        case .seconds(let seconds):
            return seconds == writtenOffsetMinutes * 60 ? .matches : .mismatch(expectedSeconds: seconds)
        case .unknownZone:
            return .unknownZone
        case .indeterminate:
            return .indeterminate
        }
    }
}


extension PinnedTimezoneRules {
    private struct Zone: Sendable {
        let start: Int
        let count: Int
        let before: Int
        let tail: Int
    }

    private struct Transition: Sendable {
        let time: Int
        let offset: Int
    }

    private struct Rule: Sendable {
        let month: Int64
        let week: Int64
        let weekday: Int64
        let seconds: Int64

        /// POSIX M.m.w.d rules are month/weekday occurrences. Week five means the last occurrence.
        /// The pinned tails use wall time, which may lie outside the nominal day.
        func utcSecond(year: Int64, before: Int) -> Int64 {
            let first = ExchangeInstant.days(fromYear: year, month: month, day: 1)
            let firstWeekday = ExchangeInstant.floorDivide(first + 4, by: 7).remainder
            let ahead = ExchangeInstant.floorDivide(weekday - firstWeekday, by: 7).remainder
            var day = first + ahead + 7 * (week - 1)
            if ExchangeInstant.civilDate(fromDays: day).month != month {
                day -= 7
            }
            return day * 86_400 + seconds - Int64(before)
        }
    }

    private struct Tail: Sendable {
        let standard: Int
        let daylight: Int
        let start: Rule
        let end: Rule

        func offset(at utcSecond: Int64) -> Int {
            guard start.month != 0 else {
                return standard
            }
            let day = ExchangeInstant.floorDivide(utcSecond, by: 86_400).quotient
            let year = ExchangeInstant.civilDate(fromDays: day).year
            let begins = start.utcSecond(year: year, before: standard)
            let ends = end.utcSecond(year: year, before: daylight)
            let isDaylight = begins < ends
                ? begins <= utcSecond && utcSecond < ends
                : !(ends <= utcSecond && utcSecond < begins)
            return isDaylight ? daylight : standard
        }
    }

    private struct Database: Sendable {
        let names: [String: Int]
        let times: [Int64]
        let offsets: [Int]
        let transitions: [Transition]
        let zones: [Zone]
        let tails: [Tail]

        init?() {
            typealias Generated = GeneratedTimezoneRules
            let bytes = Self.decode(Generated.payload)
            let expected = Generated.timeCount * 8 + Generated.offsetCount * 4 + Generated.transitionCount * 4
                + Generated.zoneCount * 8 + Generated.tailCount * 22
            let names = Self.decodeNames()
            guard bytes.count == expected, expected == Generated.byteCount, names.count == Generated.nameCount else {
                return nil
            }
            var reader = Reader(bytes: bytes)
            let times = (0..<Generated.timeCount).map { _ in Int64(bitPattern: reader.read(8)) }
            let offsets = (0..<Generated.offsetCount).map { _ in reader.signed32() }
            let transitions = (0..<Generated.transitionCount).map { _ in
                Transition(time: reader.unsigned16(), offset: reader.unsigned16())
            }
            let zones = (0..<Generated.zoneCount).map { _ in
                Zone(start: reader.unsigned16(), count: reader.unsigned16(), before: reader.unsigned16(), tail: reader.unsigned16())
            }
            let tails = (0..<Generated.tailCount).map { _ in
                Tail(standard: reader.signed32(), daylight: reader.signed32(), start: reader.rule(), end: reader.rule())
            }
            guard transitions.allSatisfy({ times.indices.contains($0.time) && offsets.indices.contains($0.offset) }),
                  zones.allSatisfy({ $0.start + $0.count <= transitions.count
                      && offsets.indices.contains($0.before) && tails.indices.contains($0.tail) }) else {
                return nil
            }
            self.names = names
            self.times = times
            self.offsets = offsets
            self.transitions = transitions
            self.zones = zones
            self.tails = tails
        }

        private static func decodeNames() -> [String: Int] {
            var names: [String: Int] = [:]
            for line in GeneratedTimezoneRules.names.split(separator: "\n") {
                let parts = line.split(separator: "|")
                guard parts.count == 2, let index = Int(parts[1]), (0..<GeneratedTimezoneRules.zoneCount).contains(index),
                      names.updateValue(index, forKey: String(parts[0])) == nil else {
                    return [:]
                }
            }
            return names
        }

        /// Decode the generated, unpadded base64 payload. This runs once for the immutable tables.
        private static func decode(_ text: String) -> [UInt8] {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(GeneratedTimezoneRules.byteCount)
            var buffer: UInt32 = 0
            var bits = 0
            for char in text.utf8 {
                let value: UInt8
                switch char {
                case 65...90: value = char - 65
                case 97...122: value = char - 97 + 26
                case 48...57: value = char - 48 + 52
                case 43: value = 62
                case 47: value = 63
                case 10: continue
                default: return []
                }
                buffer = (buffer << 6) | UInt32(value)
                bits += 6
                if bits >= 8 {
                    bits -= 8
                    bytes.append(UInt8(buffer >> bits))
                    buffer &= (UInt32(1) << bits) - 1
                }
            }
            return buffer == 0 && bits < 6 ? bytes : []
        }
        func index(for name: String) -> Int? {
            // Catalog names are ASCII; reject non-ASCII canonical-equivalent spellings.
            name.utf8.allSatisfy { $0 < 0x80 } ? names[name] : nil
        }

        func offset(for index: Int, at second: Int64) -> Int {
            let zone = zones[index]
            let end = zone.start + zone.count
            if zone.start == end || second > times[transitions[end - 1].time] {
                return tails[zone.tail].offset(at: second)
            }
            // Upper bound: the transition's new offset applies at its exact UTC second.
            var low = zone.start
            var high = end
            while low < high {
                let middle = low + (high - low) / 2
                if times[transitions[middle].time] <= second {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            return low == zone.start ? offsets[zone.before] : offsets[transitions[low - 1].offset]
        }
    }

    /// The payload's exact length is checked before any fixed-width fields are read.
    private struct Reader {
        let bytes: [UInt8]
        private var position = 0

        init(bytes: [UInt8]) {
            self.bytes = bytes
        }

        mutating func read(_ count: Int) -> UInt64 {
            var value: UInt64 = 0
            for _ in 0..<count {
                value = (value << 8) | UInt64(bytes[position])
                position += 1
            }
            return value
        }

        mutating func unsigned16() -> Int { Int(read(2)) }
        mutating func signed32() -> Int { Int(Int32(bitPattern: UInt32(read(4)))) }

        mutating func rule() -> Rule {
            Rule(month: Int64(read(1)), week: Int64(read(1)), weekday: Int64(read(1)), seconds: Int64(signed32()))
        }
    }
}
