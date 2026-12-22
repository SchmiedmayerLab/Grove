//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

/// Standalone parity driver for the generated offset reference vectors.
@main
enum TimezoneRuleParity {
    static func main() {
        var count = 0
        while let line = readLine() {
            let fields = line.split(separator: "\t")
            guard fields.count == 3, let time = Int64(fields[1]), let offset = Int(fields[2]) else {
                fatalError("Invalid reference vector")
            }
            let actual = PinnedTimezoneRules.offset(zone: String(fields[0]), utcSecond: time)
            guard actual == .seconds(offset) else {
                fatalError("Offset mismatch: \(line), actual \(actual)")
            }
            count += 1
        }
        precondition(count == 99_104)
        precondition(PinnedTimezoneRules.membership(zone: "US/Pacific") == .known)
        precondition(PinnedTimezoneRules.membership(zone: "Asia/Kathmandu") == .unknown)
        precondition(PinnedTimezoneRules.membership(zone: "america/Los_Angeles") == .unknown)
        precondition(PinnedTimezoneRules.offset(zone: "Etc/UTC", utcSecond: Int64.min) == .indeterminate)
        precondition(PinnedTimezoneRules.offset(zone: "Etc/UTC", utcSecond: Int64.max) == .indeterminate)
        print("Matched \(count) pinned reference offsets and exact name/range controls")
    }
}
