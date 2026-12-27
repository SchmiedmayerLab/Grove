//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
@testable import GroveQuestionnaireExtraction
import ModelsR4
import Testing


@Suite("Questionnaire Submission Identity")
struct QuestionnaireSubmissionIdentityTests {
    private typealias Fixtures = QuestionnaireExportFixtures

    @Test
    func existingInitializerMatchesExplicitUseOfTheResponseIdentifier() async throws {
        let guide = try Fixtures.guideRecord()
        let explicit = QuestionnaireFHIRExporter.Record(
            questionnaire: guide.questionnaire,
            response: guide.response,
            nativeSubmissionID: "home-vitals-2026-08-28"
        )
        let exporter = try Fixtures.exporter(Fixtures.producer())
        let outcomes = try await Fixtures.collect(exporter, [guide, explicit])
        let records = outcomes.compactMap(\.record)
        try #require(records.count == 2)
        #expect(records[0] == records[1])
        #expect(records[0].json == records[1].json)
    }

    @Test
    func trustedSubmissionIdentityControlsTheExportAndWithdrawal() async throws {
        let guide = try Fixtures.guideRecord()
        let first = QuestionnaireFHIRExporter.Record(
            questionnaire: guide.questionnaire, response: guide.response, nativeSubmissionID: "accepted-1"
        )
        let second = QuestionnaireFHIRExporter.Record(
            questionnaire: guide.questionnaire, response: guide.response, nativeSubmissionID: "accepted-2"
        )
        let exporter = try Fixtures.exporter(Fixtures.producer())
        let outcomes = try await Fixtures.collect(exporter, [first, second, first])
        let records = outcomes.compactMap(\.record)
        try #require(records.count == 3)
        #expect(Set(outcomes.compactMap(\.responseIdentifier)) == ["home-vitals-2026-08-28"])
        #expect(try records[0].response.identifier == guide.response.identifier)
        #expect(try records[1].response.identifier == guide.response.identifier)
        #expect(records[0].sourceRecord != records[1].sourceRecord)
        #expect(Set(records[0].outputFullURLs).isDisjoint(with: records[1].outputFullURLs))
        #expect(records[0].json == records[2].json)

        let later = try await Fixtures.collect(exporter, [first], at: Fixtures.instant.addingTimeInterval(1))
        let laterRecord = try #require(later.first?.record)
        #expect(laterRecord.sourceRecord == records[0].sourceRecord)
        #expect(laterRecord.outputFullURLs == records[0].outputFullURLs)
        #expect(laterRecord.version != records[0].version)

        let withdrawnAt = Fixtures.instant.addingTimeInterval(60)
        var withdrawals: [QuestionnaireFHIRExporter.Retraction] = []
        try await exporter.retract([.init(record: first, withdrawnAt: withdrawnAt)], at: withdrawnAt) {
            withdrawals.append($0)
        }
        let withdrawn = try #require(withdrawals.first?.record)
        #expect(withdrawn.sourceRecord == records[0].sourceRecord)
        #expect(withdrawn.sourceRecord != records[1].sourceRecord)
        let expectedTargets = try records[0].observations.compactMap { observation in
            observation.identifier?.first { (try? RoledIdentifier($0))?.role == .sourceOutput }
        }
        #expect(expectedTargets.count == 2)
        #expect(try withdrawn.provenance.target.compactMap(\.identifier) == expectedTargets)
    }

    @Test
    func refusesAnEmptyNativeSubmissionIdentityAndAResponseWithoutAnIdentifier() async throws {
        let guide = try Fixtures.guideRecord()
        let empty = QuestionnaireFHIRExporter.Record(
            questionnaire: guide.questionnaire, response: guide.response, nativeSubmissionID: ""
        )
        var response = guide.response
        response.identifier = nil
        let missing = QuestionnaireFHIRExporter.Record(
            questionnaire: guide.questionnaire, response: response, nativeSubmissionID: "accepted-1"
        )
        let exporter = try Fixtures.exporter(Fixtures.producer())
        let outcomes = try await Fixtures.collect(exporter, [empty, missing])
        try #require(outcomes.count == 2)
        guard case .refused(let emptyError) = outcomes[0].outcome, case .refused(let missingError) = outcomes[1].outcome else {
            Issue.record("Both records must be refused")
            return
        }
        #expect(emptyError == .exchangeIdentity(.missingIdentifierValue))
        #expect(missingError == .responseIdentifierMissing)
    }
}
