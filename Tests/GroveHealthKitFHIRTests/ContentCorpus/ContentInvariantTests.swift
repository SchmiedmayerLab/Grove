//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
@testable import GroveFHIRContract
@testable import GroveHealthKitFHIR
import HealthKit
import Testing


/// Invariant checks over one export, shared by the corpus pass so no vector exports twice.
enum ContentCorpusInvariants {
    /// Every output an export of `source` emitted that its source type's catalog outputs do not name, and a primary
    /// output that is not the catalog's first: identity enters only through the catalog's (role, discriminator) pairs,
    /// minted under the scope the vector exported under.
    static func uncatalogedOutputs(of outcome: ContentCorpusRecorder.Outcome, source: ContentCorpusSource) throws -> [String] {
        guard case .converted(let exports) = outcome else {
            return []
        }
        let base = ContentCorpusRecorder.inputs(for: source).base
        return try exports.map(ExportedGraph.init).flatMap { exported -> [String] in
            let type = try #require(exported.source.sourceType)
            let record = try base.identityScope.sourceRecord(
                adapterID: HealthKitAssembly.adapter.adapterID,
                sourceType: type.rawValue,
                repositoryScope: base.repositoryScope,
                nativeRecordID: exported.source.uuid.uuidString.lowercased()
            )
            var cataloged = try HealthKitContentPlan[type].outputs.map { output in
                try record.output(role: output.role, discriminator: output.discriminator)
            }
            if type == .workout {
                let sample = try #require(ContentCorpusSamples.sample(source) as? HKWorkout)
                cataloged += try workoutSegments(sample, record: record)
            }
            let emitted = [exported.identifiers.primaryOutput] + exported.identifiers.childOutputs
            var problems = emitted.filter { !cataloged.contains($0) }.map { "\($0.identifier.value) is not a cataloged output" }
            if type == .workout, emitted != cataloged {
                problems.append("workout outputs do not match every cataloged event and activity in source order")
            }
            if cataloged.first != exported.identifiers.primaryOutput {
                problems.append("the primary output is not the catalog's first")
            }
            return problems
        }
    }

    /// The guide's dynamic workout slots, derived from the source independently of the content builder.
    private static func workoutSegments(_ workout: HKWorkout, record: SourceRecordIdentity) throws -> [RoledIdentifier] {
        let events = (workout.workoutEvents ?? []).map {
            ($0.dateInterval.start, $0.dateInterval.end, "event", String($0.type.rawValue))
        }
        let activities = try workout.workoutActivities.map {
            ($0.startDate, try #require($0.endDate), "activity", String($0.workoutConfiguration.activityType.rawValue))
        }
        var occurrences: [String: Int] = [:]
        return try (events + activities).map { start, end, kind, raw in
            let coordinate = try HealthKitWorkoutSegmentIdentity.instant(start)
                + "|" + HealthKitWorkoutSegmentIdentity.instant(end) + "|" + kind + "|" + raw
            let occurrence = occurrences[coordinate, default: 0]
            occurrences[coordinate] = occurrence + 1
            return try record.output(role: "workout-segment", discriminator: "\(coordinate)|\(occurrence)")
        }
    }
}


/// The content layer's permanent invariants (oracle O6) as today's public surface states them: rule-table totality,
/// unit compatibility, the reverse map as the inverse of the forward bindings, and corpus coverage of every row.
/// (Every emitted output being cataloged runs over the whole corpus in `ContentCorpusTests`; determinism is the
/// corpus reproducing across processes; Mobile milliseconds rounding from 1970 is `HealthKitEffectiveTimeTests`.)
@Suite
struct ContentInvariantTests {
    /// Supported rows the adapter does not convert yet: five characteristics.
    private static let notYetConvertible = Set<String>([
        "HKCharacteristicTypeIdentifierBiologicalSex",
        "HKCharacteristicTypeIdentifierBloodType", "HKCharacteristicTypeIdentifierDateOfBirth",
        "HKCharacteristicTypeIdentifierFitzpatrickSkinType", "HKCharacteristicTypeIdentifierWheelchairUse"
    ]).union(Platform27Fixtures.isAvailable ? [] : Platform27Fixtures.convertibleOnlyWhereAvailable.map(\.rawValue))

    /// Platform-exclusive rows the adapter carries as recording documents: the heartbeat series, the workout route,
    /// CDA documents and the nine clinical record types.
    private static let platformDocuments: Set<String> = Set(ContentCorpusGrid.rows(prefix: "HKClinicalTypeIdentifier").map(\.sourceTypeIdentifier))
        .union([HKDataTypeIdentifierHeartbeatSeries, HKWorkoutRouteTypeIdentifier, "HKDocumentTypeIdentifierCDA"])

    /// Rows that name no sample type, so no conversion can feed them.
    private static let notSampleTypes: Set<String> = Set(ContentCorpusGrid.rows(prefix: "HKCharacteristicTypeIdentifier").map(\.sourceTypeIdentifier))
        .union(["HKDataTypeUserAnnotatedMedicationConcept"])

    /// Every generated measurement contract by id, the first catalog winning; unlike the corpus grid's, it follows
    /// the catalogs wherever they go.
    private static let contracts: [String: MeasurementContract] = Dictionary(
        (MeasurementCatalog.all + HealthKitMeasurementCatalog.all).map { ($0.id, $0) }
    ) { first, _ in first }

    /// Quantity rows that convert in a published unit binding: each one's unit measures its type.
    private static var boundQuantityRows: [(row: HealthKitContractRow, unit: HKUnit)] {
        ContentCorpusGrid.rows(prefix: "HKQuantityTypeIdentifier").compactMap { row in
            guard row.implementationStatus == .supported,
                  let type = HealthKitSourceType(rawValue: row.sourceTypeIdentifier),
                  !HealthKitContentPlan[type].outputs.isEmpty,
                  let code = row.measurementIDs.first.flatMap({ contracts[$0] })?.quantity?.code,
                  let unit = HealthKitCatalog.unit(forUCUMCode: code) else {
                return nil
            }
            return (row, unit)
        }
    }

    /// Platform-exclusive rows the adapter converts as structured clinical outputs, not as documents.
    private static let platformStructured: Set<String> = [
        "HKVisionPrescriptionTypeIdentifier",
        "HKMedicationDoseEventTypeIdentifierMedicationDoseEvent",
        "HKDataTypeUserAnnotatedMedicationConcept"
    ]

    @Test("Every supported row mints outputs except the declared not-yet set; platform-exclusive rows mint documents or structured outputs")
    func ruleTableIsTotal() throws {
        var unconverted: Set<String> = []
        var documents: Set<String> = []
        var structured: Set<String> = []
        for row in HealthKitContract.rows {
            let type = try #require(HealthKitSourceType(rawValue: row.sourceTypeIdentifier))
            let outputs = HealthKitContentPlan[type].outputs
            switch row.implementationStatus {
            case .supported where outputs.isEmpty:
                unconverted.insert(row.sourceTypeIdentifier)
            case .platformExclusive where !outputs.isEmpty:
                if Self.platformStructured.contains(row.sourceTypeIdentifier) {
                    structured.insert(row.sourceTypeIdentifier)
                    #expect(outputs.count == 1 && outputs[0].artifactFormatCode == nil, "\(row.sourceTypeIdentifier) mints \(outputs)")
                } else {
                    documents.insert(row.sourceTypeIdentifier)
                    #expect(outputs.count == 1 && outputs[0].artifactFormatCode != nil, "\(row.sourceTypeIdentifier) mints \(outputs)")
                }
            case .intentionallyUnsupported:
                #expect(outputs.isEmpty, "\(row.sourceTypeIdentifier) is intentionally unsupported but mints outputs")
            default:
                break
            }
        }
        #expect(unconverted == Self.notYetConvertible)
        #expect(documents == Self.platformDocuments)
        #expect(structured == Self.platformStructured)
    }

    @Test("Every bound quantity unit measures its source type, and both lookups of every binding agree")
    func quantityUnitsAreCompatible() throws {
        let bound = Self.boundQuantityRows
        for (row, unit) in bound where !Platform27Fixtures.isUnavailable(row.sourceTypeIdentifier) {
            let type = try #require(HKObjectType.quantityType(forIdentifier: HKQuantityTypeIdentifier(rawValue: row.sourceTypeIdentifier)))
            #expect(type.is(compatibleWith: unit), "\(row.sourceTypeIdentifier) cannot be read in \(unit.unitString)")
        }
        // The 109 unit-read quantity rows, less body-mass index: its generated contract is `HealthKitContract.bodyMassIndex`,
        // which no catalog lists (the generator refuses one that does), so `contracts` holds none (see ContentCorpusGrid).
        #expect(bound.count == 108, "\(bound.count) quantity rows convert through a unit binding")
        for binding in HealthKitCatalog.unitBindings {
            let byCode = try #require(HealthKitCatalog.unit(forUCUMCode: binding.ucumCode))
            let bySpelling = try #require(HealthKitCatalog.unit(forUnitSpelling: binding.displayUnit))
            #expect(HKQuantity(unit: binding.unit, doubleValue: 1).is(compatibleWith: byCode), "\(binding.ucumCode)")
            #expect(HKQuantity(unit: binding.unit, doubleValue: 1).is(compatibleWith: bySpelling), "\(binding.displayUnit)")
        }
    }

    @Test("The reverse map lands each measurement on the one quantity type that converts into it, and refuses the rest")
    func reverseMapInvertsTheForwardBindings() throws {
        // Every converting quantity row, whether read in its unit, as a percentage or as a platform rate.
        var forward: [String: [String]] = [:]
        for row in ContentCorpusGrid.rows(prefix: "HKQuantityTypeIdentifier") where row.implementationStatus == .supported {
            guard let type = HealthKitSourceType(rawValue: row.sourceTypeIdentifier), !HealthKitContentPlan[type].outputs.isEmpty,
                  let id = row.measurementIDs.first, Self.contracts[id]?.quantity != nil else {
                continue
            }
            forward[id, default: []].append(row.sourceTypeIdentifier)
        }
        var mismatches: [String] = []
        for contract in MeasurementCatalog.all + HealthKitMeasurementCatalog.all {
            // The projection's map, read without building a sample: HealthKit raises on samples it refuses to create.
            let projected = (HealthKitSampleProjection.projections[contract.id]?.sourceType)
                .flatMap { $0.hasPrefix("HKQuantityTypeIdentifier") ? $0 : nil }
            let expected = forward[contract.id].flatMap { $0.count == 1 ? $0.first : nil }
            if projected != expected {
                mismatches.append("\(contract.id): \(projected ?? "refused") != \(expected ?? "refused")")
            }
        }
        #expect(mismatches.isEmpty, "\(mismatches)")
        #expect(forward.values.contains { $0.count > 1 }, "some measurement is bound to several types and must refuse")
    }

    @Test("Every row that names a sample type has a corpus vector converting it")
    func everySampleRowIsInTheCorpus() {
        let converted = Set(ContentCorpusGrid.vectors.compactMap { vector -> String? in
            guard case .convert(let source) = vector.input else {
                return nil
            }
            return source.record.sourceTypeIdentifier
        })
        // The grid builds no sample of a platform 27 type on a system that lacks it.
        let missing = Set(HealthKitContract.rows.map(\.sourceTypeIdentifier).filter { !Platform27Fixtures.isUnavailable($0) })
            .subtracting(Self.notSampleTypes).subtracting(converted)
        #expect(missing.isEmpty, "rows without a conversion vector: \(missing.sorted())")
    }
}


extension ContentCorpusRecord {
    /// The source type a record of this payload converts as.
    var sourceTypeIdentifier: String {
        switch self {
        case .quantity(let type, _, _), .category(let type, _), .correlation(let type, _), .assessment(let type, _),
             .clinicalRecord(let type, _, _), .bare(let type, _):
            type
        case .workout: HKWorkoutTypeIdentifier
        case .stateOfMind: HKSampleType.stateOfMindType().identifier
        case .electrocardiogram: HKObjectType.electrocardiogramType().identifier
        case .heartbeatSeries: HKDataTypeIdentifierHeartbeatSeries
        case .workoutRoute: HKWorkoutRouteTypeIdentifier
        case .cdaDocument: "HKDocumentTypeIdentifierCDA"
        case .visionPrescription: HKObjectType.visionPrescriptionType().identifier
        case .medicationDoseEvent: "HKMedicationDoseEventTypeIdentifierMedicationDoseEvent"
        }
    }
}

#endif
