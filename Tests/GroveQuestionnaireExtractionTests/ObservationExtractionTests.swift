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


/// Projects the implementation guide's Home Vitals pair and holds the result to the contract.
///
/// The pair is vendored byte-for-byte from `grove-fhir` (`questionnaire/fixtures/extraction`),
/// so what these tests exercise is exactly what the guide documents.
/// Decoders for the guide's committed bundle, kept flat and minimal.
private struct GoldenIdentifier: Decodable {
    let value: String
}

private struct GoldenEntryExt: Decodable {
    let valueIdentifier: GoldenIdentifier
}

private struct GoldenResource: Decodable {
    let resourceType: String
}

private struct GoldenEntry: Decodable {
    let fullUrl: String
    let `extension`: [GoldenEntryExt]
    let resource: GoldenResource
}

private struct GoldenBundle: Decodable {
    let timestamp: String
    let entry: [GoldenEntry]
}


@Suite("Questionnaire Observation Extraction")
struct ObservationExtractionTests {
    // MARK: Fixtures

    private static let previewIdentityExtension = Extension(
        url: "https://example.org/fhir/StructureDefinition/private-link",
        value: .reference(Reference(reference: "Patient/preview-private"))
    )

    private static func removeMagnitude(from item: inout QuestionnaireResponseItem) throws {
        let answer = try #require(item.answer?.first)
        guard case .quantity(var quantity) = answer.value else {
            Issue.record("The fixture answer has no quantity")
            return
        }
        quantity.value = nil
        item.answer?[0].value = .quantity(quantity)
    }

    private static func fixture<Resource: Decodable>(_ name: String, as type: Resource.Type) throws -> Resource {
        let url = try #require(Bundle.module.url(
            forResource: name,
            withExtension: "json"
        ))
        return try JSONDecoder().decode(Resource.self, from: Data(contentsOf: url))
    }

    /// The guide's deployment, as the projection seam takes it.
    private static func context() throws -> QuestionnaireExtractionContext {
        QuestionnaireExtractionContext(
            patient: try QuestionnaireExportFixtures.patient,
            subject: try QuestionnaireExportFixtures.pseudonym,
            identityScope: try QuestionnaireExportFixtures.identityScope,
            repositoryScope: try QuestionnaireExportFixtures.repositoryScope,
            conversionInstant: QuestionnaireExportFixtures.instant
        )
    }

    /// The projected record, shared with the conformance fixture emitter.
    static func projectedRecord() throws -> ExchangeRecord {
        try projected().record
    }

    private static func projected() throws -> (record: ExchangeRecord, observations: [Observation]) {
        let record = try QuestionnaireExchangeProjection.exchangeRecord(
            questionnaire: try fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self),
            response: try fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self),
            context: try context()
        )
        return (record, try record.observations)
    }

    private static func observation(
        _ observations: [Observation],
        code: String
    ) throws -> Observation {
        try #require(observations.first {
            $0.code.coding?.first?.code?.value?.string == code
        })
    }

    private static func syntheticPair(
        code: (system: String, value: String),
        marking: Extension,
        answer: QuestionnaireResponseItemAnswer.ValueX,
        type: QuestionnaireItemType = .choice
    ) throws -> (ModelsR4.Questionnaire, ModelsR4.QuestionnaireResponse) {
        var questionnaire = try fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        var item = QuestionnaireItem(
            linkId: "synthetic".asFHIRStringPrimitive(),
            type: FHIRPrimitive(type)
        )
        item.code = [
    Coding(
                code: code.value.asFHIRStringPrimitive(),
                system: FHIRPrimitive(FHIRURI(stringLiteral: code.system))
            )
        ]
        item.extension = [marking]
        questionnaire.item = (questionnaire.item ?? []) + [item]
        var response = try fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        var answered = QuestionnaireResponseItem(linkId: "synthetic".asFHIRStringPrimitive())
        answered.answer = [QuestionnaireResponseItemAnswer(value: answer)]
        response.item = (response.item ?? []) + [answered]
        return (questionnaire, response)
    }

    /// The Home Vitals response without the named items, as a form filler leaves questions the
    /// participant skipped; a group left with no answered child is omitted with them.
    private static func response(skipping linkIDs: Set<String>) throws -> ModelsR4.QuestionnaireResponse {
        func answered(_ items: [QuestionnaireResponseItem]) -> [QuestionnaireResponseItem] {
            items.compactMap { item -> QuestionnaireResponseItem? in
                guard let linkID = item.linkId.value?.string, !linkIDs.contains(linkID) else {
                    return nil
                }
                guard let children = item.item else {
                    return item
                }
                let remaining = answered(children)
                guard !remaining.isEmpty else {
                    return nil
                }
                var kept = item
                kept.item = remaining
                return kept
            }
        }
        var response = try fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        response.item = answered(response.item ?? [])
        return response
    }

    /// The Home Vitals instrument with the named top-level item declared `required`.
    private static func questionnaire(requiring linkID: String) throws -> ModelsR4.Questionnaire {
        var questionnaire = try fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let index = try #require(questionnaire.item?.firstIndex { $0.linkId.value?.string == linkID })
        questionnaire.item?[index].required = FHIRPrimitive(FHIRBool(true))
        return questionnaire
    }

    // MARK: The Guide's Worked Example

    @Test("The Home Vitals pair extracts its two documented Observations")
    func extractsTwoObservations() throws {
        let (_, observations) = try Self.projected()
        #expect(observations.count == 2)
        let codes = Set(observations.compactMap { $0.code.coding?.first?.code?.value?.string })
        #expect(codes == ["29463-7", "85354-9"])
    }

    @Test("The weight takes the moment of answering and the answered unit")
    func weightCarriesAuthoredAndUnit() throws {
        let (_, observations) = try Self.projected()
        let weight = try Self.observation(observations, code: "29463-7")
        guard case .quantity(let value)? = weight.value else {
            Issue.record("weight has no quantity")
            return
        }
        #expect(value.value?.value?.decimal == 72.5)
        #expect(value.code?.value?.string == "kg")
        guard case .dateTime(let effective)? = weight.effective else {
            Issue.record("weight has no effectiveDateTime")
            return
        }
        let expected: DateTime = "2026-08-28T08:32:00-07:00"
        #expect(effective.value == expected)
    }

    @Test("The panel lands both readings on one Observation")
    func panelCarriesBothComponents() throws {
        let (_, observations) = try Self.projected()
        let panel = try Self.observation(observations, code: "85354-9")
        let components = try #require(panel.component)
        #expect(components.count == 2)
        #expect(panel.value == nil)
        var byCode: [String: ObservationComponent] = [:]
        for component in components {
            if let code = component.code.coding?.first?.code?.value?.string {
                byCode[code] = component
            }
        }
        guard case .quantity(let systolic)? = byCode["8480-6"]?.value,
              case .quantity(let diastolic)? = byCode["8462-4"]?.value else {
            Issue.record("panel components are not quantities")
            return
        }
        #expect(systolic.value?.value?.decimal == 118)
        #expect(diastolic.value?.value?.decimal == 76)
        #expect(systolic.code?.value?.string == "mm[Hg]")
    }

    @Test("Synthetic Home Vitals items preview the exact exchange measurement fields")
    func previewMatchesExchangeMeasurements() throws {
        let questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        let preview = try QuestionnaireObservationPreview.project(
            questionnaire: questionnaire, responseItems: try #require(response.item)
        )
        let (_, observations) = try Self.projected()
        #expect(preview.count == 2)
        #expect(preview.map { $0.code.coding?.first?.code?.value?.string } == ["29463-7", "85354-9"])
        #expect(preview.count == observations.count)
        for (measurement, observation) in zip(preview, observations) {
            #expect(measurement.code == observation.code)
            #expect(measurement.categories == observation.category ?? [])
            #expect(measurement.categories.first?.coding?.first?.code?.value?.string == "vital-signs")
        }
        let weight = try #require(preview.first)
        guard case .scalar(let scalar) = weight.content, case .quantity(let value) = scalar else {
            Issue.record("The preview weight has no quantity")
            return
        }
        #expect(scalar == observations.first?.value)
        #expect(value.value?.value?.decimal == 72.5)
        #expect(value.system?.value?.url.absoluteString == "http://unitsofmeasure.org")
        #expect(value.code?.value?.string == "kg")

        let panel = try #require(preview.last)
        guard case .panel(let components) = panel.content else {
            Issue.record("The blood pressure preview has no panel")
            return
        }
        #expect(components.map { $0.code.coding?.first?.code?.value?.string } == ["8480-6", "8462-4"])
        #expect(components == observations.last?.component)
        for (component, reading) in zip(components, [118, 76]) {
            guard case .quantity(let quantity)? = component.value else {
                Issue.record("The preview panel component has no quantity")
                return
            }
            #expect(quantity.value?.value?.decimal == Decimal(reading))
            #expect(quantity.unit?.value?.string == "mmHg")
            #expect(quantity.code?.value?.string == "mm[Hg]")
        }
    }

    @Test("Preview strips reference extensions and element metadata from quantities and categories")
    func previewStripsQuantityAndCategoryMetadata() throws {
        var questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        var items = try #require(response.item)
        let identity = Self.previewIdentityExtension
        let weight = try #require(items.firstIndex { $0.linkId.value?.string == "body-weight" })
        guard case .quantity(var quantity)? = items[weight].answer?.first?.value else {
            Issue.record("The fixture weight has no quantity")
            return
        }
        let magnitude = try #require(Decimal(string: "72.51234567890123456789"))
        quantity.value = FHIRPrimitive(FHIRDecimal(magnitude))
        quantity.comparator = FHIRPrimitive(.lessThan)
        items[weight].answer?[0].value = .quantity(quantity)
        let expected = try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: items)
        quantity.id = "private-quantity".asFHIRStringPrimitive()
        quantity.extension = [identity]
        quantity.value?.extension = [identity]
        quantity.comparator?.id = "private-comparator"
        quantity.comparator?.extension = [identity]
        items[weight].answer?[0].value = .quantity(quantity)
        let definition = try #require(questionnaire.item?.firstIndex { $0.linkId.value?.string == "body-weight" })
        var category = try #require(questionnaire.item?[definition].extractionCategories.first)
        category.id = "private-category".asFHIRStringPrimitive()
        category.extension = [identity]
        category.coding?[0].extension = [identity]
        category.coding?[0].code?.extension = [identity]
        let marker = try #require(questionnaire.item?[definition].extension?.firstIndex {
            $0.url.value?.url.absoluteString == ExtractionCanonical.observationExtractCategory
        })
        questionnaire.item?[definition].extension?[marker].value = .codeableConcept(category)
        let preview = try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: items)
        #expect(preview == expected)
        guard case .scalar(.quantity(let value))? = preview.first?.content else {
            Issue.record("The preview weight has no quantity")
            return
        }
        #expect(value.value == FHIRPrimitive(FHIRDecimal(magnitude)))
        #expect(value.comparator == FHIRPrimitive(.lessThan))
    }

    @Test("Preview refuses quantities without a magnitude", arguments: ["body-weight", "systolic"])
    func previewRefusesUnitOnlyQuantity(linkID: String) throws {
        let questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        var items = try #require(response.item)
        if linkID == "body-weight" {
            let weight = try #require(items.firstIndex { $0.linkId.value?.string == linkID })
            try Self.removeMagnitude(from: &items[weight])
        } else {
            let panel = try #require(items.firstIndex { $0.linkId.value?.string == "blood-pressure" })
            var children = try #require(items[panel].item)
            let component = try #require(children.firstIndex { $0.linkId.value?.string == linkID })
            try Self.removeMagnitude(from: &children[component])
            items[panel].item = children
        }
        #expect(throws: ObservationExtractionError.answerMissing(linkID: linkID)) {
            try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: items)
        }
    }

    @Test("Preview refuses a partially answered panel")
    func previewRefusesIncompletePanel() throws {
        let questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let response = try Self.response(skipping: ["diastolic"])
        #expect(throws: ObservationExtractionError.componentIncomplete(measurement: "blood-pressure", missing: "8462-4")) {
            try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: try #require(response.item))
        }
    }

    @Test("Preview refuses repeated siblings before extraction can select only the first")
    func previewRefusesRepeatedOccurrences() throws {
        var questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        let definition = try #require(questionnaire.item?.firstIndex { $0.linkId.value?.string == "blood-pressure" })
        questionnaire.item?[definition].repeats = FHIRPrimitive(FHIRBool(true))
        var items = try #require(response.item)
        let panel = try #require(items.first { $0.linkId.value?.string == "blood-pressure" })
        items.append(panel)
        #expect(throws: QuestionnaireObservationPreview.LayoutError.repeatedResponseItem(linkID: "blood-pressure")) {
            try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: items)
        }
    }

    @Test("Preview refuses answer-nested items the extraction walk cannot visit")
    func previewRefusesAnswerNestedItems() throws {
        var questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        let linkID = "measured-blood-pressure".asFHIRStringPrimitive()
        var parent = QuestionnaireItem(linkId: linkID, type: FHIRPrimitive(.boolean))
        parent.item = try #require(questionnaire.item?.filter { $0.linkId.value?.string == "blood-pressure" })
        questionnaire.item = [parent]
        var answer = QuestionnaireResponseItemAnswer(value: .boolean(FHIRPrimitive(FHIRBool(true))))
        answer.item = try #require(response.item?.filter { $0.linkId.value?.string == "blood-pressure" })
        var parentResponse = QuestionnaireResponseItem(linkId: linkID)
        parentResponse.answer = [answer]
        #expect(throws: QuestionnaireObservationPreview.LayoutError.answerNestedResponseItems(linkID: "measured-blood-pressure")) {
            try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: [parentResponse])
        }
    }

    @Test("Every Observation takes the response's exact authored instant, and issues it")
    func everyObservationTakesAuthored() throws {
        let (_, observations) = try Self.projected()
        let authored: DateTime = "2026-08-28T08:32:00-07:00"
        for observation in observations {
            guard case .dateTime(let effective)? = observation.effective else {
                Issue.record("observation has no effectiveDateTime")
                continue
            }
            #expect(effective.value == authored)
            #expect(observation.issued != nil)
        }
    }

    @Test("A measurement that is only ever effective over a Period does not extract")
    func periodEffectiveMeasurementIsRefused() throws {
        let (questionnaire, response) = try Self.syntheticPair(
            code: (
                system: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-mobile-measurement",
                value: "step-count-total"
            ),
            marking: Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtract)),
                value: .boolean(FHIRPrimitive(FHIRBool(true)))
            ),
            answer: .integer(FHIRPrimitive(FHIRInteger(8432)))
        )
        #expect(throws: ObservationExtractionError.measurementRequiresEffectivePeriod(
            linkID: "synthetic",
            measurement: "step-count"
        )) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("Every output carries the envelope: identities, subject, manual entry, derivation")
    func outputsCarryTheMobileEnvelope() throws {
        let (_, observations) = try Self.projected()
        for observation in observations {
            let roles = Set(observation.identifier?.compactMap {
                $0.type?.coding?.first?.code?.value?.string
            } ?? [])
            #expect(roles == ["source-record", "source-output"])
            #expect(observation.subject?.reference?.value?.string.hasPrefix("urn:uuid:") == true)
            #expect(observation.performer == [try #require(observation.subject)])
            #expect(observation.derivedFrom?.count == 1)
            let recording = observation.extension?.first {
                $0.url.value?.url.absoluteString.hasSuffix("grove-recording-method") == true
            }
            guard case .coding(let method)? = recording?.value else {
                Issue.record("recording method missing")
                continue
            }
            #expect(method.code?.value?.string == "manual-entry")
        }
    }

    @Test("The writer context becomes the application and host snapshots")
    func writerContextBecomesDevices() throws {
        let devices = try Self.projected().record.devices
        #expect(devices.count == 2)
        let application = try #require(devices.first { $0.parent != nil })
        let host = try #require(devices.first { $0.parent == nil })
        #expect(application.deviceName?.first?.name.value?.string == "Grove Questionnaire Client")
        #expect(application.identifier?.contains(try QuestionnaireExportFixtures.writer().applicationIdentifier.fhirIdentifier) == true)
        #expect(application.statedVersions == ["531975": "1.4.0", "build": "1402"])
        #expect(host.modelNumber?.value?.string == "iPhone17,1")
        #expect(host.statedVersions == ["os-name": "iOS", "os-version": "26.0", "os-build": "23A341"])
    }

    @Test("One transform Provenance targets every projected output")
    func provenanceTargetsEveryOutput() throws {
        let (record, observations) = try Self.projected()
        let provenance = try record.provenance
        #expect(provenance.activity?.coding?.first?.code?.value?.string == "transform")
        #expect(provenance.target.count == observations.count)
        #expect(provenance.agent.first?.type?.coding?.first?.code?.value?.string == "assembler")
    }

    @Test("The Bundle carries the Patient, and every reference resolves inside it")
    func bundleIsClosed() throws {
        let entries = try #require(try Self.projected().record.bundle.entry)
        #expect(entries.count == 7)
        let urls = Set(entries.compactMap { $0.fullUrl?.value?.url.absoluteString })
        let kinds = entries.compactMap { entry -> String? in
            guard let resource = entry.resource else {
                return nil
            }
            return ResourceProxy(with: resource.get()).resourceType
        }
        #expect(kinds.contains("Patient"))
        var references: [String] = []
        func collect(_ value: Any) {
            let mirror = Mirror(reflecting: value)
            for child in mirror.children {
                if let reference = child.value as? Reference,
                   let literal = reference.reference?.value?.string {
                    references.append(literal)
                }
                collect(child.value)
            }
        }
        for entry in entries {
            collect(entry as Any)
        }
        for reference in references {
            #expect(urls.contains(reference), "\(reference) does not resolve inside the Bundle")
        }
    }

    @Test("The projection is deterministic")
    func projectionIsDeterministic() throws {
        let first = try Self.projected().record
        let second = try Self.projected().record
        #expect(first.json == second.json)
    }

    // MARK: The Guide's Golden Bundle

    /// The projection reproduces the guide's committed bundle wherever the guide's content is the projection's.
    ///
    /// The Patient, the response and both Observations keep the guide's fullUrls, so their keys match it byte for byte.
    /// The Device snapshots and the record version digest whole bodies, and the guide writes those by hand: its Device
    /// versions state no display and name the operating system first, and its codes state displays the catalog does not.
    /// `guidesBundleRecomputes` holds those keys to the guide's own bytes instead.
    @Test("Keys and fullUrls match the guide's bundle wherever the content does")
    func matchesTheGuidesExchangeBundle() throws {
        let url = try #require(Bundle.module.url(forResource: "HomeVitals_bundle", withExtension: "json"))
        let golden = try JSONDecoder().decode(GoldenBundle.self, from: Data(contentsOf: url))
        let (record, observations) = try Self.projected()
        let bundle = try record.bundle

        #expect(bundle.timestamp?.value?.description == golden.timestamp)

        let entries = try #require(bundle.entry)
        #expect(entries.compactMap { $0.resource?.resourceType } == golden.entry.map(\.resource.resourceType))
        for (mine, theirs) in zip(entries, golden.entry) where !["Device", "Provenance"].contains(theirs.resource.resourceType) {
            let key = mine.extension?.first.flatMap { marker -> Identifier? in
                if case .identifier(let identifier) = marker.value {
                    return identifier
                }
                return nil
            }
            #expect(key?.value?.value?.string == theirs.extension[0].valueIdentifier.value)
            #expect(mine.fullUrl?.value?.url.absoluteString == theirs.fullUrl)
        }

        // The guide publishes these under testVectors.identities as
        // questionnaire-extraction-{source-record,body-weight-output,blood-pressure-output},
        // pinning Swift/Python cross-implementation equality of every contract preimage.
        let canonical: [String: String] = [
            "29463-7": "v0:test-key:1:oY5ARo6F_wNj5wVdtFqORMdUwZ__B9kQ6GW1RSaEz10",
            "85354-9": "v0:test-key:1:ljzpyfYa15oOpj_A37-cd-_8JXqQwwfomR9iT0gct6g"
        ]
        let sourceRecord = "v0:test-key:1:7_7dmqTFxPH01QGTycmp8nIPty7WwphH2X0ZaV-p3wk"
        for observation in observations {
            let code = try #require(observation.code.coding?.first?.code?.value?.string)
            var values: [String: String] = [:]
            for identifier in observation.identifier ?? [] {
                if let role = identifier.type?.coding?.first?.code?.value?.string {
                    values[role] = identifier.value?.value?.string ?? ""
                }
            }
            #expect(values["source-record"] == sourceRecord)
            #expect(values["source-output"] == canonical[code])
        }
    }

    /// Reads the guide's Bundle as a consumer does, and recomputes what only the key holder can: the record version and
    /// every content key, which the guide publishes under testVectors.identities as
    /// questionnaire-extraction-{record-version,host-snapshot,bundle-application-snapshot,patient-snapshot,response-snapshot}.
    @Test("The guide's bundle reads back as one record, and every key it publishes recomputes")
    func guidesBundleRecomputes() throws {
        let url = try #require(Bundle.module.url(forResource: "HomeVitals_bundle", withExtension: "json"))
        let json = try Data(contentsOf: url)
        let scope = try QuestionnaireExportFixtures.identityScope
        let record = try ExchangeRecord(validating: json)
        #expect(record.kind == .active)
        #expect(record.subject == (try QuestionnaireExportFixtures.pseudonym))
        #expect(record.version.identifier.identifier.value == "v0:test-key:1:H_iEPBKNxgb-K0JbTwCz6mVOwPfYE_5v7eed793rkfk")
        try record.verifyVersion(in: scope)
        let graph = try ExchangeGraph(validating: json, kind: .active)
        try graph.validateDerivedKeys(in: scope)
        let keys = graph.bundle.entry?.compactMap { entry -> String? in
            guard case .identifier(let key)? = entry.extension?.first?.value else {
                return nil
            }
            return key.value?.value?.string
        } ?? []
        #expect(Set(keys).isSuperset(of: [
            "v0:test-key:1:BJ68B1Ln-JzOKPDWOevEmnjQNsX0BheIosEdSGgRV1A",
            "v0:test-key:1:fZBQIWIeM0SUmHvsH68yGnBNNNz_jdJ9SFkWOMGuxKw",
            "v0:test-key:1:0Bqdjt59Tx6RlSNPK625TzKjLgrZiw6OHtnobZsfskk",
            "v0:test-key:1:vWEnqVYPn6NbY1B5nX_YLI1qCplp7GrCquUM2owmsRU"
        ]))
    }

    // MARK: Beyond the Guide's Example

    @Test("Workout segment codes remain bound to their declared systems", arguments: [
        ("lap", "grove-workout-segment-type", true),
        ("running", "grove-workout-activity", true),
        ("running", "grove-workout-segment-type", false),
        ("lap", "grove-workout-activity", false),
        ("not-a-segment", "grove-workout-segment-type", false),
        ("running", "not-a-system", false)
    ])
    func workoutSegmentResultBindings(code: String, system: String, admitted: Bool) {
        #expect(MeasurementCatalog.workoutSegment.admitsResult(
            code: code,
            system: "https://grovealliance.org/fhir/mobile/CodeSystem/\(system)"
        ) == admitted)
    }

    @Test("A coded answer uses allowedValues when the catalog has no display-bearing resultCodes")
    func codedAnswerUsesAllowedValues() throws {
        let contract = HealthKitMeasurementCatalog.bladderIncontinence
        #expect(contract.resultCodes.isEmpty)
        let system = try #require(contract.resultCodeSystem)
        let (questionnaire, response) = try Self.syntheticPair(
            code: (system: contract.code.system, value: contract.code.code),
            marking: Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtract)),
                value: .boolean(FHIRPrimitive(FHIRBool(true)))
            ),
            answer: .coding(Coding(
                code: FHIRPrimitive(FHIRString("mild"), extension: [Self.previewIdentityExtension]),
                extension: [Self.previewIdentityExtension],
                id: "private-choice".asFHIRStringPrimitive(),
                system: FHIRPrimitive(FHIRURI(stringLiteral: system)),
                userSelected: FHIRPrimitive(FHIRBool(true))
            ))
        )
        let extracted = try QuestionnaireObservationExtractor(questionnaire: questionnaire).extract(response: response)
        let measurement = try #require(extracted.first { $0.contract.id == contract.id })
        guard case .codeableConcept(let concept) = measurement.value else {
            Issue.record("coded answer did not extract as a CodeableConcept")
            return
        }
        #expect(concept.coding?.first?.code?.value?.string == "mild")
        #expect(concept.coding?.first?.extension == [Self.previewIdentityExtension])
        let previews = try QuestionnaireObservationPreview.project(
            questionnaire: questionnaire, responseItems: try #require(response.item)
        )
        let matching = previews.filter { preview in
            preview.code.coding?.contains {
                $0.system?.value?.url.absoluteString == contract.code.system && $0.code?.value?.string == contract.code.code
            } == true
        }
        try #require(matching.count == 1)
        guard case .scalar(.codeableConcept(let preview))? = matching.first?.content else {
            Issue.record("The preview answer is not coded")
            return
        }
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preview)) as? [String: Any]
        let codings = try #require(encoded?["coding"] as? [[String: String]])
        #expect(codings == [["system": system, "code": "mild"]])
    }

    @Test("Boolean previews keep false and strip primitive metadata")
    func booleanPreviewMatchesExtractedValue() throws {
        let contract = HealthKitMeasurementCatalog.bladderIncontinence
        let (questionnaire, response) = try Self.syntheticPair(
            code: (system: contract.code.system, value: contract.code.code),
            marking: Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtract)),
                value: .boolean(FHIRPrimitive(FHIRBool(true)))
            ),
            answer: .boolean(FHIRPrimitive(FHIRBool(false), extension: [Self.previewIdentityExtension])),
            type: .boolean
        )
        let items = try #require(response.item)
        let extracted = try QuestionnaireObservationExtractor(questionnaire: questionnaire).extract(response: response)
        let measurement = try #require(extracted.last)
        let previews = try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: items)
        let preview = try #require(previews.last)
        #expect(preview.content == measurement.value.observationContent)
        #expect(preview.content == .scalar(.boolean(FHIRPrimitive(FHIRBool(false)))))
    }

    @Test("A coded answer the measurement admits extracts as a CodeableConcept")
    func codedAnswerExtracts() throws {
        let (questionnaire, response) = try Self.syntheticPair(
            code: (
                system: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-mobile-measurement",
                value: "intermenstrual-bleeding"
            ),
            marking: Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtract)),
                value: .boolean(FHIRPrimitive(FHIRBool(true)))
            ),
            answer: .coding(Coding(
                code: "present".asFHIRStringPrimitive(),
                system: FHIRPrimitive(FHIRURI(
                    stringLiteral: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-intermenstrual-bleeding"
                ))
            ))
        )
        let record = try QuestionnaireExchangeProjection.exchangeRecord(
            questionnaire: questionnaire,
            response: response,
            context: try Self.context()
        )
        let bleeding = try Self.observation(record.observations, code: "intermenstrual-bleeding")
        guard case .codeableConcept(let concept)? = bleeding.value else {
            Issue.record("coded answer did not extract as a CodeableConcept")
            return
        }
        #expect(concept.coding?.first?.code?.value?.string == "present")
    }

    @Test("A coded answer outside the measurement's admitted set refuses")
    func codedAnswerOutsideTheSetRefuses() throws {
        let (questionnaire, response) = try Self.syntheticPair(
            code: (
                system: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-mobile-measurement",
                value: "intermenstrual-bleeding"
            ),
            marking: Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtract)),
                value: .boolean(FHIRPrimitive(FHIRBool(true)))
            ),
            answer: .coding(Coding(
                code: "torrential".asFHIRStringPrimitive(),
                system: FHIRPrimitive(FHIRURI(
                    stringLiteral: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-intermenstrual-bleeding"
                ))
            ))
        )
        #expect(throws: ObservationExtractionError.answerNotInMeasurement(
            linkID: "synthetic",
            code: "torrential"
        )) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("A member relationship refuses until its linkage exists")
    func memberRelationshipRefuses() throws {
        let (questionnaire, response) = try Self.syntheticPair(
            code: (
                system: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-mobile-measurement",
                value: "intermenstrual-bleeding"
            ),
            marking: Extension(
                url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.observationExtract)),
                value: .code("member".asFHIRStringPrimitive())
            ),
            answer: .coding(Coding(
                code: "present".asFHIRStringPrimitive(),
                system: FHIRPrimitive(FHIRURI(
                    stringLiteral: "https://grovealliance.org/fhir/mobile/CodeSystem/grove-intermenstrual-bleeding"
                ))
            ))
        )
        #expect(throws: ObservationExtractionError.unsupportedRelationship(
            linkID: "synthetic",
            relationship: "member"
        )) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("A panel of integer answers takes the unit its questionnaire-unit fixes")
    func integerComponentsTakeTheFixedUnit() throws {
        var questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let panelIndex = try #require(questionnaire.item?.firstIndex { $0.linkId.value?.string == "blood-pressure" })
        let fixedUnit = Extension(
            url: FHIRPrimitive(FHIRURI(stringLiteral: ExtractionCanonical.questionnaireUnit)),
            value: .coding(Coding(
                code: "mm[Hg]".asFHIRStringPrimitive(),
                display: "mm[Hg]".asFHIRStringPrimitive(),
                system: FHIRPrimitive(FHIRURI(stringLiteral: "http://unitsofmeasure.org"))
            ))
        )
        let components = questionnaire.item?[panelIndex].item?.map { child in
            var child = child
            child.type = FHIRPrimitive(.integer)
            child.extension = (child.extension ?? []).filter {
                $0.url.value?.url.absoluteString == ExtractionCanonical.observationExtract
            } + [fixedUnit]
            return child
        }
        questionnaire.item?[panelIndex].item = components
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        let answeredIndex = try #require(response.item?.firstIndex { $0.linkId.value?.string == "blood-pressure" })
        let readings: [(linkID: String, value: Int32)] = [("systolic", 118), ("diastolic", 76)]
        response.item?[answeredIndex].item = readings.map { reading in
            var item = QuestionnaireResponseItem(linkId: reading.linkID.asFHIRStringPrimitive())
            item.answer = [QuestionnaireResponseItemAnswer(value: .integer(FHIRPrimitive(FHIRInteger(reading.value))))]
            return item
        }
        let record = try QuestionnaireExchangeProjection.exchangeRecord(
            questionnaire: questionnaire,
            response: response,
            context: try Self.context()
        )
        let panel = try Self.observation(record.observations, code: "85354-9")
        var byCode: [String: Quantity] = [:]
        for component in panel.component ?? [] {
            if let code = component.code.coding?.first?.code?.value?.string,
               case .quantity(let quantity)? = component.value {
                byCode[code] = quantity
            }
        }
        #expect(byCode["8480-6"]?.value?.value?.decimal == 118)
        #expect(byCode["8462-4"]?.value?.value?.decimal == 76)
        #expect(byCode["8480-6"]?.code?.value?.string == "mm[Hg]")
        #expect(byCode["8462-4"]?.code?.value?.string == "mm[Hg]")
    }

    // MARK: Unanswered Items

    @Test("A skipped optional panel leaves the answered measurement to extract")
    func skippedPanelLeavesTheAnsweredMeasurement() throws {
        let record = try QuestionnaireExchangeProjection.exchangeRecord(
            questionnaire: try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self),
            response: try Self.response(skipping: ["systolic", "diastolic"]),
            context: try Self.context()
        )
        let observations = try record.observations
        #expect(observations.count == 1)
        #expect(observations.first?.code.coding?.first?.code?.value?.string == "29463-7")
    }

    @Test("A skipped optional measurement leaves the answered panel to extract")
    func skippedMeasurementLeavesTheAnsweredPanel() throws {
        // The item stays in the response with no answer: a skip reads the same either way.
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        let weightIndex = try #require(response.item?.firstIndex { $0.linkId.value?.string == "body-weight" })
        response.item?[weightIndex].answer = nil
        let record = try QuestionnaireExchangeProjection.exchangeRecord(
            questionnaire: try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self),
            response: response,
            context: try Self.context()
        )
        let observations = try record.observations
        #expect(observations.count == 1)
        let panel = try Self.observation(observations, code: "85354-9")
        #expect(panel.component?.count == 2)
    }

    @Test("A response answering no marked item extracts nothing and states no record")
    func unansweredResponseExtractsNothing() throws {
        let questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let response = try Self.response(skipping: ["body-weight", "systolic", "diastolic"])
        let extracted = try QuestionnaireObservationExtractor(questionnaire: questionnaire).extract(response: response)
        #expect(extracted.isEmpty)
        #expect(try QuestionnaireObservationPreview.project(
            questionnaire: questionnaire, responseItems: try #require(response.item)
        ).isEmpty)
        #expect(throws: ObservationExtractionError.noExtractableMeasurements) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("A required measurement left unanswered extracts nothing and keeps the others")
    func requiredUnansweredMeasurementExtractsNothing() throws {
        // `required` binds only while the item is enabled, which extraction cannot evaluate; the pair
        // validator enforces it. Refusing here would drop every other reading of the response.
        let record = try QuestionnaireExchangeProjection.exchangeRecord(
            questionnaire: try Self.questionnaire(requiring: "body-weight"),
            response: try Self.response(skipping: ["body-weight"]),
            context: try Self.context()
        )
        let observations = try record.observations
        #expect(observations.count == 1)
        _ = try Self.observation(observations, code: "85354-9")
    }

    @Test("A panel answered only in part refuses rather than dropping the answered reading")
    func partiallyAnsweredPanelRefuses() throws {
        #expect(throws: ObservationExtractionError.componentIncomplete(measurement: "blood-pressure", missing: "8462-4")) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self),
                response: try Self.response(skipping: ["diastolic"]),
                context: try Self.context()
            )
        }
    }

    // MARK: Refusals

    @Test("A panel component must declare the catalog code system", arguments: ["https://example.org/other-measurements", nil] as [String?])
    func panelComponentRequiresItsCodeSystem(system: String?) throws {
        var questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let panel = try #require(questionnaire.item?.firstIndex { $0.linkId.value?.string == "blood-pressure" })
        let systolic = try #require(questionnaire.item?[panel].item?.firstIndex { $0.linkId.value?.string == "systolic" })
        questionnaire.item?[panel].item?[systolic].code?[0].system = system.map { FHIRPrimitive(FHIRURI(stringLiteral: $0)) }
        let response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        let extractor = QuestionnaireObservationExtractor(questionnaire: questionnaire)

        if system == nil {
            #expect(throws: ObservationExtractionError.itemCodeMissing(linkID: "systolic")) {
                try extractor.extract(response: response)
            }
        } else {
            #expect(throws: ObservationExtractionError.componentNotInMeasurement(linkID: "systolic", code: "8480-6")) {
                try extractor.extract(response: response)
            }
        }
    }

    @Test("An instrument marking nothing refuses before any identity is minted")
    func unmarkedInstrumentRefuses() throws {
        var questionnaire: ModelsR4.Questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        let response: ModelsR4.QuestionnaireResponse = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        questionnaire.item = questionnaire.item?.map { item in
            var item = item
            item.extension = nil
            item.item = item.item?.map { child in
                var child = child
                child.extension = nil
                return child
            }
            return item
        }
        #expect(try QuestionnaireObservationPreview.project(
            questionnaire: questionnaire, responseItems: try #require(response.item)
        ).isEmpty)
        #expect(throws: ObservationExtractionError.noExtractableMeasurements) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("Synthetic items preview without admission metadata while an in-progress response refuses")
    func inProgressResponseRefuses() throws {
        let questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        response.status = FHIRPrimitive(.inProgress)
        response.subject = nil
        response.identifier = nil
        response.authored = nil
        response.questionnaire = nil
        response.extension = nil
        let preview = try QuestionnaireObservationPreview.project(
            questionnaire: questionnaire, responseItems: try #require(response.item)
        )
        #expect(preview.map { $0.code.coding?.first?.code?.value?.string } == ["29463-7", "85354-9"])
        #expect(throws: ObservationExtractionError.responseNotCompleted(status: "in-progress")) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
        response.status = FHIRPrimitive(.completed)
        #expect(throws: ObservationExtractionError.subjectMissing) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("An answer in the wrong unit does not project")
    func wrongUnitRefuses() throws {
        let questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        let weightIndex = try #require(response.item?.firstIndex { $0.linkId.value?.string == "body-weight" })
        guard case .quantity(var quantity)? = response.item?[weightIndex].answer?.first?.value else {
            Issue.record("weight answer is not a quantity")
            return
        }
        quantity.code = "[lb_av]".asFHIRStringPrimitive()
        response.item?[weightIndex].answer?[0].value = .quantity(quantity)
        let expected = ObservationExtractionError.unitMismatch(linkID: "body-weight", expected: "kg", answered: "[lb_av]")
        #expect(throws: expected) {
            try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: try #require(response.item))
        }
        #expect(throws: expected) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("A response with several answers cannot silently project only one")
    func multipleAnswersRefuseInPreviewAndExchange() throws {
        let questionnaire = try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self)
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        let weightIndex = try #require(response.item?.firstIndex { $0.linkId.value?.string == "body-weight" })
        let answer = try #require(response.item?[weightIndex].answer?.first)
        response.item?[weightIndex].answer = [answer, answer]
        let expected = ObservationExtractionError.multipleAnswers(linkID: "body-weight")
        #expect(throws: expected) {
            try QuestionnaireObservationPreview.project(questionnaire: questionnaire, responseItems: try #require(response.item))
        }
        #expect(throws: expected) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: questionnaire,
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("A response authored by someone other than the subject refuses instead of being re-attributed")
    func foreignAuthorRefuses() throws {
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        response.author = Reference(reference: "Practitioner/caregiver-7".asFHIRStringPrimitive())
        #expect(throws: ObservationExtractionError.authorIsNotTheSubject) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self),
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("A response sourced from someone other than the subject refuses")
    func foreignSourceRefuses() throws {
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        response.source = Reference(reference: "RelatedPerson/partner-2".asFHIRStringPrimitive())
        #expect(throws: ObservationExtractionError.sourceIsNotTheSubject) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self),
                response: response,
                context: try Self.context()
            )
        }
    }

    @Test("An authorless response states no performer instead of inventing one")
    func authorlessResponseStatesNoPerformer() throws {
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        response.author = nil
        let record = try QuestionnaireExchangeProjection.exchangeRecord(
            questionnaire: try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self),
            response: response,
            context: try Self.context()
        )
        for observation in try record.observations {
            #expect(observation.performer == nil)
        }
    }

    @Test("A response without writer context does not project")
    func missingWriterContextRefuses() throws {
        var response = try Self.fixture("HomeVitals_response", as: ModelsR4.QuestionnaireResponse.self)
        response.extension = response.extension?.filter {
            $0.url.value?.url.absoluteString.hasSuffix("grove-questionnaire-writer-context") == false
        }
        #expect(throws: ObservationExtractionError.writerContextMissing) {
            try QuestionnaireExchangeProjection.exchangeRecord(
                questionnaire: try Self.fixture("HomeVitals_questionnaire", as: ModelsR4.Questionnaire.self),
                response: response,
                context: try Self.context()
            )
        }
    }
}
