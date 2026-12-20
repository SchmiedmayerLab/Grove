//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import Testing


struct ExchangeRecordEntryTests {
    @Test
    func entryRangesIdentifyExactCanonicalTokensForBothLifecycleKinds() throws {
        for record in [try ExchangeRecordFixtures.record(), try ExchangeRecordFixtures.retraction()] {
            let bundle = try #require(try JSONSerialization.jsonObject(with: record.json) as? [String: Any])
            let entries = try #require(bundle["entry"] as? [[String: Any]])
            #expect(record.entries.count == entries.count)
            let urls = try entries.map { try #require($0["fullUrl"] as? String) }
            #expect(record.entries.map(\.fullURL) == urls)
            let first = try #require(record.entries.first)
            let last = try #require(record.entries.last)
            #expect(Data(record.json.prefix(first.range.lowerBound)) == Data("{\"entry\":[".utf8))
            #expect(record.json[last.range.upperBound] == UInt8(ascii: "]"))
            var rebuilt = Data()
            for (index, entry) in record.entries.enumerated() {
                let bytes = record.json.subdata(in: entry.range)
                let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                #expect(object["fullUrl"] as? String == entry.fullURL)
                if index > 0 {
                    let preceding = record.entries[index - 1]
                    #expect(entry.range.lowerBound == preceding.range.upperBound + 1)
                    rebuilt.append(UInt8(ascii: ","))
                }
                rebuilt.append(bytes)
            }
            #expect(rebuilt == record.json.subdata(in: first.range.lowerBound..<last.range.upperBound))
            #expect(try ExchangeRecord(validating: record.json).entries == record.entries)
        }
    }
}
