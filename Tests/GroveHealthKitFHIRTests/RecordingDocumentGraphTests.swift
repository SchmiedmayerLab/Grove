//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)
import Foundation
@testable import GroveFHIRContract
import Testing

struct RecordingDocumentGraphTests {
    @Test
    func checkedRecordingUsesOriginalEntry() throws {
        let bytes = try CheckedInResources.goldens.data(named: "heartbeat-series", withExtension: "json")
        _ = try ExchangeGraph(validating: bytes, kind: .active)
        let result = try ExchangeGraph.inspectReceivedRecordingProfiles(json: bytes, kind: .active)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.code == "profile.graph-coverage" && $0.location == "Bundle.entry[0].resource" })
        #expect(!result.diagnostics.contains {
            $0.code == "profile.unsupported-claim" && $0.location == "Bundle.entry[0].resource"
        })
    }

    @Test(arguments: [ExchangeGraphRule.sensorRecordingDocumentFormat, .sensorRecordingDocumentEmbeddedIntegrity])
    func checkedRecordingRetainsTypedRefusals(rule: ExchangeGraphRule) throws {
        let bytes = try CheckedInResources.goldens.data(named: "heartbeat-series", withExtension: "json")
        var bundle = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var entries = try #require(bundle["entry"] as? [[String: Any]])
        var document = try #require(entries[0]["resource"] as? [String: Any])
        var content = try #require(document["content"] as? [[String: Any]])
        if rule == .sensorRecordingDocumentFormat {
            var format = try #require(content[0]["format"] as? [String: Any])
            format["code"] = "outside-registered-recording-formats"
            content[0]["format"] = format
        } else {
            var attachment = try #require(content[0]["attachment"] as? [String: Any])
            attachment["size"] = 1
            content[0]["attachment"] = attachment
        }
        document["content"] = content
        entries[0]["resource"] = document
        bundle["entry"] = entries
        let changed = try JSONSerialization.data(withJSONObject: bundle)
        do {
            _ = try ExchangeGraph.inspectReceivedRecordingProfiles(json: changed, kind: .active)
            Issue.record("Expected the existing checked recording policy to refuse the graph")
        } catch let failure as ExchangeGraph.ReceivedJSONFailure {
            #expect(failure.graphError.diagnostic.code == rule.rawValue)
            do {
                _ = try ExchangeGraph(validating: changed, kind: .active)
                Issue.record("Ordinary graph validation accepted the same invalid recording")
            } catch {
                #expect(error == failure.graphError)
            }
        }
    }
}
#endif
