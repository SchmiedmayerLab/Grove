//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveFHIRContract
@testable import GroveQuestionnaireExtraction
import ModelsR4
import Testing


/// A change to the guide's Home Vitals response that leaves it answering both measurements, one in a way no record can state.
enum UnreadableAnswer: CaseIterable {
    case repeatedPanel
    case repeatedComponent
    case missingComponent
    case weightWithoutNumber
    case weightAsABoolean

    func apply(to response: inout ModelsR4.QuestionnaireResponse) throws {
        var items = try #require(response.item)
        let weight = try #require(items.firstIndex { $0.linkId.value?.string == "body-weight" })
        let panel = try #require(items.firstIndex { $0.linkId.value?.string == "blood-pressure" })
        let components = try #require(items[panel].item)
        switch self {
        case .repeatedPanel:
            items.append(items[panel])
        case .repeatedComponent:
            items[panel].item = components + components.prefix(1)
        case .missingComponent:
            items[panel].item = Array(components.prefix(1))
        case .weightWithoutNumber:
            items[weight].answer?[0].value = .quantity(Quantity(code: "kg", system: "http://unitsofmeasure.org", unit: "kg"))
        case .weightAsABoolean:
            items[weight].answer?[0].value = .boolean(FHIRPrimitive(FHIRBool(true)))
        }
        response.item = items
    }
}


/// A marking beneath the guide's body weight that does not extract.
enum UnextractableNestedMarking: CaseIterable {
    case member
    case derived
    case component
    case uncatalogedCode
    case periodMeasurement
    case contradictoryMarking

    /// The question, added beneath the weight.
    var item: QuestionnaireItem {
        let relationship: FHIRPrimitive<FHIRString> = switch self {
        case .member: "member"
        case .derived: "derived"
        case .component: "component"
        case .uncatalogedCode, .periodMeasurement: "independent"
        case .contradictoryMarking: "unknown"
        }
        let code = self == .periodMeasurement ? MeasurementCatalog.stepCount.code : MeasurementCatalog.heartRate.code
        var item = QuestionnaireItem(linkId: "nested", type: FHIRPrimitive(.integer))
        item.code = [
            Coding(
                code: self == .uncatalogedCode ? "not-in-the-catalog" : code.code.asFHIRStringPrimitive(),
                system: code.system.asFHIRURIPrimitive()
            )
        ]
        item.extension = [
            Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtract)),
                value: .code(relationship)
            )
        ]
        return item
    }
}


/// A projected response is withdrawn through the retraction path, which takes back its whole source record (questionnaire
/// guide `responses.md`, lifecycle and participation metadata).
@Suite("Questionnaire Retraction")
struct QuestionnaireFHIRExporterRetractionTests {
    private typealias Fixtures = QuestionnaireExportFixtures

    private static let withdrawnAt = Fixtures.instant.addingTimeInterval(86_400)

    private static func retract(
        _ exporter: QuestionnaireFHIRExporter,
        _ withdrawals: [QuestionnaireFHIRExporter.Withdrawal],
        at instant: Date = withdrawnAt
    ) async throws -> [QuestionnaireFHIRExporter.Retraction] {
        var retractions: [QuestionnaireFHIRExporter.Retraction] = []
        try await exporter.retract(withdrawals, at: instant) { retractions.append($0) }
        return retractions
    }

    /// The retraction of `record`, withdrawn at `withdrawnAt` and recorded at `instant`.
    private static func retraction(
        of record: QuestionnaireFHIRExporter.Record,
        withdrawnAt: Date = withdrawnAt,
        at instant: Date = withdrawnAt
    ) async throws -> ExchangeRecord {
        let exporter = try Fixtures.exporter(Fixtures.producer())
        return try #require(try await retract(exporter, [.init(record: record, withdrawnAt: withdrawnAt)], at: instant).first?.record)
    }

    private static func identifier(_ observation: Observation, _ role: GroveIdentifierRole) -> Identifier? {
        observation.identifier?.first { (try? RoledIdentifier($0))?.role == role }
    }

    @Test("A retraction lists exactly the Observations the export emitted, under their source-output identities")
    func targetsTheExportedObservations() async throws {
        let exporter = try Fixtures.exporter(Fixtures.producer())
        let record = try Fixtures.guideRecord()
        let exported = try await #require(try Fixtures.collect(exporter, [record]).first?.record)
        let retractions = try await Self.retract(exporter, [.init(record: record, withdrawnAt: Self.withdrawnAt)])
        #expect(retractions.map(\.responseIdentifier) == ["home-vitals-2026-08-28"])
        let retraction = try #require(retractions.first?.record)
        #expect(retraction.kind == .retraction)
        #expect(retraction.outputFullURLs.isEmpty)
        let provenance = try retraction.provenance

        let observations = try exported.observations
        let outputs = observations.compactMap { Self.identifier($0, .sourceOutput) }
        #expect(outputs.count == observations.count && !outputs.isEmpty)
        #expect(provenance.target.compactMap(\.identifier) == outputs)
        for target in provenance.target {
            #expect(target.type?.value?.url.absoluteString == "Observation")
            let roles = (target.extension ?? []).filter { $0.url == Canonicals.retractionTargetRole }.compactMap { role -> String? in
                if case .code(let code)? = role.value { code.value?.string } else { nil }
            }
            #expect(roles == ["primary-output"])
        }
        let sourceRecord = try #require(observations.first.flatMap { Self.identifier($0, .sourceRecord) })
        #expect(provenance.entity?.map(\.what.identifier) == [sourceRecord])
        #expect(retraction.sourceRecord == exported.sourceRecord)
        #expect(provenance.occurred == .dateTime(FHIRPrimitive(try ExchangeInstant.fhirDateTime(Self.withdrawnAt))))
    }

    @Test("A retraction is keyed by its source record and carries no record version")
    func keyFollowsTheSourceRecord() async throws {
        let retraction = try await Self.retraction(of: Fixtures.guideRecord())
        #expect(retraction.version.identifier.role == .recordRetraction)
        #expect(try retraction.provenance.extension == nil)
        try retraction.verifyVersion(in: Fixtures.identityScope)
        #expect(try ExchangeRecord(validating: retraction.json).version == retraction.version)
    }

    @Test("A retraction's application Device states its Apple bundle identifier, as every adapter's does")
    func applicationDeviceStatesItsBundleIdentifier() async throws {
        let retraction = try await Self.retraction(of: Fixtures.guideRecord())
        let application = try #require(try retraction.devices.first { $0.parent != nil })
        let stated = (application.identifier ?? []).filter { $0.system == HealthKitContract.appleBundleIdentifierSystem }
        #expect(stated.map { $0.value?.value?.string } == ["org.grovealliance.example.app"])
    }

    /// The first accepted retraction of a source record wins, and every later report repeats its key.
    @Test("A retraction reported again repeats its key, whatever its instants")
    func reportedAgainRepeatsTheKey() async throws {
        let first = try await Self.retraction(of: Fixtures.guideRecord())
        let again = try await Self.retraction(of: Fixtures.guideRecord())
        #expect(again == first)
        let later = try await Self.retraction(
            of: Fixtures.guideRecord(),
            withdrawnAt: Self.withdrawnAt.addingTimeInterval(1),
            at: Self.withdrawnAt.addingTimeInterval(60)
        )
        #expect(later.json != first.json)
        #expect(later.version == first.version)
    }

    /// Only the source record addresses a retraction: it withdraws the whole response, whichever revision names it.
    @Test("A retraction of another revision of the pair takes back the same source record under the same key")
    func anotherRevisionHasTheSameKey() async throws {
        let guide = try await Self.retraction(of: Fixtures.guideRecord())
        let partial = try await Self.retraction(of: Fixtures.guideRecord { response in
            response.item = response.item?.filter { $0.linkId.value?.string != "blood-pressure" }
        })
        #expect(try partial.provenance.target.count == guide.provenance.target.count - 1)
        #expect(partial.sourceRecord == guide.sourceRecord)
        #expect(partial.version == guide.version)
    }

    @Test("The producer's application states the retraction, whichever writer the response names")
    func theProducerStatesTheRetraction() async throws {
        let retraction = try await Self.retraction(of: Fixtures.guideRecord())
        let names = try retraction.devices.compactMap { $0.deviceName?.first?.name.value?.string }
        #expect(names == ["Grove Example App"])
    }

    @Test("Retractions pack into a Bundle of their own, once per source record")
    func retractionsPackAlone() async throws {
        let other = try Fixtures.guideRecord { response in
            response.identifier = Identifier(system: response.identifier?.system, value: "home-vitals-2026-08-29")
        }
        let first = try await Self.retraction(of: Fixtures.guideRecord())
        let second = try await Self.retraction(of: other)
        var packer = ExchangeBundlePacker(kind: .retraction)
        #expect(try packer.insert(first) == .inserted)
        #expect(try packer.insert(second) == .inserted)
        #expect(try packer.insert(first) == .duplicate)
        let active = try await Fixtures.exported(Fixtures.guideRecord())
        #expect(throws: ExchangeBundlePacker.Failure.mixedKinds) {
            try packer.insert(active)
        }
        let bundle = try packer.bundle(packedAt: Self.withdrawnAt)
        #expect(bundle.kind == .retraction)
        #expect(try bundle.records().map(\.version) == [first.version, second.version])
    }

    @Test("A pair the export refuses is refused alike, and the call goes on")
    func refusedPairEmitsNothing() async throws {
        let exporter = try Fixtures.exporter(Fixtures.producer())
        let inProgress = try Fixtures.guideRecord { $0.status = FHIRPrimitive(.inProgress) }
        let retractions = try await Self.retract(exporter, [
            .init(record: inProgress, withdrawnAt: Self.withdrawnAt),
            .init(record: try Fixtures.guideRecord(), withdrawnAt: Self.withdrawnAt)
        ])
        guard case .refused(let refusal) = retractions.first?.outcome else {
            Issue.record("the in-progress response was not refused")
            return
        }
        #expect(refusal == .responseNotCompleted(status: "in-progress"))
        #expect(retractions.map { $0.record != nil } == [false, true])
    }

    /// An earlier revision of the pair, or an earlier release that kept the first of two readings, may have exported the
    /// record, so what the answers state never keeps a response from being withdrawn.
    @Test("A response the export refuses for its answers is withdrawn all the same", arguments: UnreadableAnswer.allCases)
    func unreadableAnswersAreWithdrawn(_ answer: UnreadableAnswer) async throws {
        let exporter = try Fixtures.exporter(Fixtures.producer())
        let record = try Fixtures.guideRecord(changing: answer.apply)
        #expect(try await Fixtures.collect(exporter, [record]).first?.record == nil)
        let retraction = try await Self.retraction(of: record)
        let guide = try await Self.retraction(of: Fixtures.guideRecord())
        #expect(retraction.version == guide.version)
        #expect(try retraction.provenance.target.map(\.identifier) == guide.provenance.target.map(\.identifier))
    }

    /// Releases that passed over every marking beneath a marked item exported these pairs, so the markings the export
    /// refuses now never keep a response from being withdrawn.
    @Test("A response whose instrument the export refuses for a nested marking is withdrawn all the same", arguments: UnextractableNestedMarking.allCases)
    func unextractableNestedMarkingsAreWithdrawn(_ marking: UnextractableNestedMarking) async throws {
        let exporter = try Fixtures.exporter(Fixtures.producer())
        let guide = try Fixtures.guideRecord()
        var questionnaire = guide.questionnaire
        let weight = try #require(questionnaire.item?.firstIndex { $0.linkId.value?.string == "body-weight" })
        questionnaire.item?[weight].item = [marking.item]
        let record = QuestionnaireFHIRExporter.Record(questionnaire: questionnaire, response: guide.response)
        #expect(try await Fixtures.collect(exporter, [record]).first?.record == nil)
        let retraction = try await Self.retraction(of: record)
        let guideRetraction = try await Self.retraction(of: guide)
        #expect(retraction.version == guideRetraction.version)
        #expect(try retraction.provenance.target.map(\.identifier) == guideRetraction.provenance.target.map(\.identifier))
    }

    /// Earlier releases passed over a component that no marked panel takes up, but not over the measurements beneath it, so
    /// they exported the weight in both cases.
    @Test("A response whose instrument the export refuses for a component without a panel is withdrawn all the same", arguments: [false, true])
    func componentsWithoutAPanelAreWithdrawn(weightIsBeneathTheComponent: Bool) async throws {
        let guide = try Fixtures.guideRecord()
        var questionnaire = guide.questionnaire
        var response = guide.response
        let weight = try #require(questionnaire.item?.first { $0.linkId.value?.string == "body-weight" })
        var panel = try #require(questionnaire.item?.first { $0.linkId.value?.string == "blood-pressure" })
        if weightIsBeneathTheComponent {
            var component = try #require(panel.item?.first)
            component.item = [weight]
            questionnaire.item = [component]
            var answered = QuestionnaireResponseItem(linkId: component.linkId)
            answered.item = response.item?.filter { $0.linkId.value?.string == "body-weight" }
            response.item = [answered]
        } else {
            panel.extension = nil
            questionnaire.item = [weight, panel]
        }
        let record = QuestionnaireFHIRExporter.Record(questionnaire: questionnaire, response: response)
        #expect(try await Fixtures.collect(Fixtures.exporter(Fixtures.producer()), [record]).first?.record == nil)
        let retraction = try await Self.retraction(of: record)
        let guideRetraction = try await Self.retraction(of: guide)
        #expect(retraction.version == guideRetraction.version)
        #expect(try retraction.provenance.target.map(\.identifier) == guideRetraction.provenance.target.prefix(1).map(\.identifier))
    }

    @Test("A withdrawal instant no FHIR dateTime can state is refused, and a recorded instant none can state ends the call")
    func unstatableInstants() async throws {
        let exporter = try Fixtures.exporter(Fixtures.producer())
        let farFuture = Date(timeIntervalSince1970: 1e12)
        let retractions = try await Self.retract(exporter, [.init(record: try Fixtures.guideRecord(), withdrawnAt: farFuture)])
        guard case .refused(.exchangeIdentity(.invalidInstant))? = retractions.first?.outcome else {
            Issue.record("the withdrawal instant was not refused: \(String(describing: retractions.first?.outcome))")
            return
        }
        let withdrawal = QuestionnaireFHIRExporter.Withdrawal(record: try Fixtures.guideRecord(), withdrawnAt: Self.withdrawnAt)
        await #expect(throws: ExchangeIdentityError.invalidInstant) {
            try await exporter.retract([withdrawal], at: farFuture) { _ in }
        }
    }
}
