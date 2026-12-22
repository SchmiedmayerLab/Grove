//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import GroveFHIRContract
@testable import GroveQuestionnaireFHIR
import ModelsR4
import Testing


struct QuestionnaireCorpusAdmissionTests {
    private struct Manifest: Decodable {
        struct Case: Decodable {
            let id: String
            let inputSHA256: String
            let inputBytes: Int
            let resourceType: String
            let snapshotIdentity: [String]
            let expectedScoped: String
            let requiredLocation: String?
        }

        struct Pair: Decodable {
            let instrumentID: String
            let responseID: String
            let instrumentSHA256: String
            let responseSHA256: String
            let canonical: String
        }

        struct SupportGraph: Decodable {
            let file: String
            let inputSHA256: String
            let inputBytes: Int
            let responseIndex: Int
        }

        let supportGraph: SupportGraph
        let nativeAdmissionQualified: Bool
        let cases: [Case]
        let pairs: [Pair]
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_QUESTIONNAIRE_CORPUS_DIR"] != nil))
    func originalStandaloneResourcesAndExplicitPairs() throws {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["GROVE_QUESTIONNAIRE_CORPUS_DIR"]))
        let bytes = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        try #require(digest(bytes) == "a031b4ec8a1e4446ffd61a4b4f8513bc7bb4c5724cf85c16d2cd718312d4da6c")
        let manifest = try JSONDecoder().decode(Manifest.self, from: bytes)
        try #require(manifest.cases.count == 52 && manifest.pairs.count == 4 && !manifest.nativeAdmissionQualified)
        var eligible = 0
        for row in manifest.cases {
            let input = try Data(contentsOf: directory.appendingPathComponent(row.id + ".json"))
            try #require(input.count == row.inputBytes && digest(input) == row.inputSHA256)
            let written = try LosslessJSONValue(parsing: input)
            let scoped = try QuestionnaireProfileInspection.inspect(written, expectedType: row.resourceType)
            if row.expectedScoped == "unsupported" {
                #expect(!scoped.selected && scoped.result.outcome == .indeterminate)
            } else {
                eligible += 1
                #expect(scoped.selected)
                try #require(row.snapshotIdentity.count == 3)
                if let location = row.requiredLocation {
                    #expect(scoped.result.outcome == .invalid)
                    #expect(scoped.result.diagnostics.contains { $0.code == "profile.generated-structural" && $0.location == location })
                } else {
                    #expect(scoped.result.outcome == .indeterminate)
                }
            }
        }
        #expect(eligible == 17)
        for pair in manifest.pairs {
            let instrument = try Data(contentsOf: directory.appendingPathComponent(pair.instrumentID + ".json"))
            let response = try Data(contentsOf: directory.appendingPathComponent(pair.responseID + ".json"))
            try #require(digest(instrument) == pair.instrumentSHA256 && digest(response) == pair.responseSHA256)
            let typedInstrument = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: instrument)
            let typedResponse = try JSONDecoder().decode(ModelsR4.QuestionnaireResponse.self, from: response)
            let canonical = try #require(typedResponse.questionnaire?.value)
            let version = try #require(canonical.version)
            #expect(canonical.url.absoluteString + "|" + version == pair.canonical)
            let validator = PairValidator()
            let expected = validator.issues(questionnaire: typedInstrument, response: typedResponse)
            let result = try QuestionnairePairInspection.inspect(questionnaire: instrument, response: response, validator: validator)
            #expect(result.questionnaire.selected && result.response.selected)
            #expect(result.pair == .issues(expected))
            #expect(result.questionnaire.result.outcome != .valid && result.response.result.outcome != .valid)
        }
        let graph = try Data(contentsOf: directory.appendingPathComponent(manifest.supportGraph.file))
        try #require(graph.count == manifest.supportGraph.inputBytes && digest(graph) == manifest.supportGraph.inputSHA256)
        let graphResult = try ExchangeGraph.inspectReceivedQuestionnaireProfiles(json: graph, kind: .active)
        #expect(graphResult.outcome != .valid)
        #expect(graphResult.diagnostics.contains {
            $0.code == "profile.graph-coverage" && $0.location == "Bundle.entry[\(manifest.supportGraph.responseIndex)].resource"
        })
        #expect(!WearableProfileValidator.admissionQualified)
    }
}
