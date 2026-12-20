//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
import Foundation
import Testing

@testable import GroveFHIRContract

struct AudiogramValueInvariantTests {
    private let identity = GeneratedAudiogramValues.profile

    private func inspect(_ url: String, arm: String, value: LosslessJSONValue) throws -> ProfileValidationResult {
        let child: LosslessJSONValue = .object(["url": .string(url), arm: value])
        return try AudiogramValueInvariants.inspectExtension(
            .object(["url": .string(identity[1]), "extension": .array([child])]), profileIdentity: identity
        )
    }

    @Test(arguments: ["-1", "0", "0.01"])
    func frequency(_ text: String) throws {
        let result = try inspect("frequency", arm: "valueQuantity", value: .object(["value": .number(text)]))
        #expect(result.outcome == (text == "0.01" ? .indeterminate : .invalid))
        if result.outcome == .invalid {
            #expect(result.diagnostics.first?.code == "healthkit-audiogram-frequency-1")
            #expect(result.diagnostics.first?.reason.contains("12629") == true)
            #expect(result.diagnostics.first?.location == "Extension.extension[0].valueQuantity")
        }
    }

    @Test
    func ranges() throws {
        let low: LosslessJSONValue = .object(["value": .number("-4.5")])
        let high: LosslessJSONValue = .object(["value": .number("1")])
        let partial: LosslessJSONValue = .object(["_value": .object(["id": .string("partial")])])
        for fields in [["low": low], ["high": high], ["low": low, "high": high], ["low": partial, "high": high]] {
            #expect(try inspect("clampingRange", arm: "valueRange", value: .object(fields)).outcome == .indeterminate)
        }
        for fields in [["id": .string("empty-range")], ["low": high, "high": low], ["low": high, "high": high]] as [[String: LosslessJSONValue]] {
            let result = try inspect("clampingRange", arm: "valueRange", value: .object(fields))
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.first?.code == "healthkit-audiogram-clamping-1")
            #expect(result.diagnostics.first?.reason.contains("12783") == true)
            #expect(result.diagnostics.first?.location == "Extension.extension[0].valueRange")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_OBSERVATION_PROFILE_CORPUS_DIR"] != nil))
    func receivedPanelSelectsOriginalSliceAndOffset() throws {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_OBSERVATION_PROFILE_CORPUS_DIR"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("audiogram.json"))
        var root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var components = try #require(root["component"] as? [[String: Any]])
        var outer = try #require(components[0]["extension"] as? [[String: Any]])
        var children = try #require(outer[0]["extension"] as? [[String: Any]])
        var quantity = try #require(children[0]["valueQuantity"] as? [String: Any])
        quantity["value"] = 0
        children[0]["valueQuantity"] = quantity
        children.reverse()
        outer[0]["extension"] = children
        components[0]["extension"] = outer
        components.reverse()
        root["component"] = components
        let input = try JSONSerialization.data(withJSONObject: root)
        let evidence = try ObservationProfileInspection.inspect(input)
        let findings = evidence.result.diagnostics.filter { $0.code == "healthkit-audiogram-frequency-1" }
        #expect(findings.count == 1 && findings.first?.reason.contains("4263") == true)
        #expect(findings.first?.location == "Observation.component[2].extension[0].extension[3].valueQuantity")
    }
}
