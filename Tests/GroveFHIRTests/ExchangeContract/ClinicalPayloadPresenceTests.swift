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

struct ClinicalPayloadPresenceTests {
    private let profiles = [
        ("attachment", 384, "a07f71e03d1b20b78a2f352ea256eab1f1b6f9c892cb50f715b03a3c88094c93"),
        ("document", 618, "562fad7e4d7cae90b0edc396b1d84be9cebc112dc19709b976ad8ec2131da9fc")
    ]
    private let annotation = #"{"extension":[{"url":"https://example.org/status","valueString":"test"}]}"#
    private let data = #","data":"AQ==""#
    private let url = #","url":"https://example.org/v1""#

    private func evaluate(
        _ rows: [String], _ kind: String, budget: Int = 4096, version: String = "0.10.0"
    ) throws -> InheritedInvariantEvaluator.Evaluation? {
        let content = rows.map { #"{"attachment":{"contentType":"application/json"\#($0)}}"# }.joined(separator: ",")
        let json = #"{"resourceType":"DocumentReference","content":[\#(content)]}"#
        return try evaluateJSON(json, kind, budget: budget, version: version)
    }

    private func evaluateJSON(
        _ json: String, _ kind: String, budget: Int = 4096, version: String = "0.10.0"
    ) throws -> InheritedInvariantEvaluator.Evaluation? {
        let written = try LosslessJSONValue(parsing: Data(json.utf8))
        let identity = [
            "org.grovealliance.fhir.clinical-records#0.10.0",
            "https://grovealliance.org/fhir/clinical-records/StructureDefinition/grove-clinical-record-" + kind,
            version
        ]
        var remaining = budget
        return try ClinicalPayloadPresence.evaluate(written, profileIdentity: identity, remaining: &remaining)
    }

    @Test
    func writtenPairMatrix() throws {
        let dataExtension = #","_data":"# + annotation
        let urlExtension = #","_url":"# + annotation
        let rows = ["", data, dataExtension, data + dataExtension].flatMap { left in
            ["", url, urlExtension, url + urlExtension].map { left + $0 }
        }
        let expected = [
            false, true, true, true,
            true, false, false, false,
            true, false, false, false,
            true, false, false, false
        ]
        for (kind, id, fingerprint) in profiles {
            let result = try #require(try evaluate(rows, kind))
            #expect(result.unresolved.isEmpty)
            #expect(result.findings.map(\.passed) == expected)
            for (index, finding) in result.findings.enumerated() {
                #expect(finding.occurrenceIndices == [index, 0])
                #expect(finding.rule == ProfileRuleIdentity(id: id, fingerprint: fingerprint))
            }
        }
    }

    @Test
    func unsupportedSiblingDefersEntireRule() throws {
        let malformed = [
            "A", "AAA", "AAAAA", "", "====", "A===", "AQ=A", "AAAA====", "AA==AAAA", "AA=A====",
            "AB==", "AAB=", "/x==", "AA-_", "AA?=", "ÅA=", "AQ==    ", #"AQ==\n"#, "AA A"
        ].map { #","data":"\#($0)""# }
        let other = [
            #","data":null"#, #","data":false"#, #","data":12"#, #","data":{}"#, #","data":["AQ=="]"#,
            #","dataBase64Binary":"AQ==""#, #","url":false"#, #","url":null"#, #","url":"bad uri""#,
            #","url":"https:///v1""#, #","url":["https://example.org"]"#, #","_data":[] "#,
            #","_url":null"#, #","_url":{"id":"x"}"#, #","_data":{"extension":[]}"#,
            #","_data":{"extension":[{"url":"https://example.org"}]}"#,
            #","_data":{"extension":[{"url":"https://example.org","valueString":1}]}"#,
            #","_url":{"extension":[{"url":"bad uri","valueString":"x"}]}"#,
            #","_url":{"extension":[{"url":"https://example.org","valueBoolean":true}]}"#,
            data + #","_data":{}"#, url + #","_url":{"extra":1}"#, #","modifierExtension":[]"#
        ]
        for (kind, id, _) in profiles {
            for row in malformed + other {
                let result = try #require(try evaluate([data, "", row], kind))
                #expect(result.findings.isEmpty)
                #expect(result.unresolved == [id])
            }
        }
    }

    @Test
    func paddingBits() {
        let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        for (value, character) in alphabet.enumerated() {
            let onePad = InheritedInvariantEvaluator.Arm.canonicalBase64("AA\(character)=")
            let twoPads = InheritedInvariantEvaluator.Arm.canonicalBase64("A\(character)==")
            #expect(onePad == value.isMultiple(of: 4))
            #expect(twoPads == value.isMultiple(of: 16))
        }
    }

    @Test
    func supportedEncodingsAndScope() throws {
        let rows = ["AQ==", "AQI=", "AQID", "+/8=", "/w==", #"A\u0051=="#, String(repeating: "A", count: 8192)]
            .map { #","data":"\#($0)""# }
        for (kind, id, _) in profiles {
            let result = try #require(try evaluate(rows, kind))
            #expect(result.findings.map(\.passed) == Array(repeating: true, count: rows.count))
            let exhausted = try #require(try evaluate(rows, kind, budget: 2))
            #expect(exhausted.unresolved == [id])
            #expect(exhausted.findings.isEmpty)
            let wrongRelease = try evaluate(rows, kind, version: "0.10.1")
            #expect(wrongRelease == nil)
        }
        let unrelated = try evaluate(rows, "unrelated")
        #expect(unrelated == nil)
    }

    @Test
    func unsupportedAncestorDefersEntireRule() throws {
        let fields = [
            #""_resourceType":{"id":"x"}"#, #""modifierExtension":[]"#, #""_modifierExtension":{}"#,
            #""implicitRules":"https://example.org/rules""#, #""_implicitRules":"# + annotation
        ]
        let good = #"{"attachment":{"data":"AQ=="}}"#
        for (kind, id, _) in profiles {
            for field in fields {
                let inputs = [
                    #"{"resourceType":"DocumentReference",\#(field),"content":[\#(good),\#(good)]}"#,
                    #"{"resourceType":"DocumentReference","content":[\#(good),{\#(field),"attachment":{"data":"AQ=="}}]}"#,
                    #"{"resourceType":"DocumentReference","content":[\#(good),{"attachment":{\#(field),"data":"AQ=="}}]}"#
                ]
                for json in inputs {
                    let result = try #require(try evaluateJSON(json, kind))
                    #expect(result.findings.isEmpty)
                    #expect(result.unresolved == [id])
                }
            }
        }
    }

    @Test
    func cancellationPropagates() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try ClinicalPayloadPresenceTests().evaluate([#","data":"AQ==""#], "attachment")
        }
        var cancelled = false
        do {
            try await task.value
        } catch is CancellationError {
            cancelled = true
        }
        #expect(cancelled)
    }
}
