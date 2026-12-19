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
import ModelsR4
import Testing


@Suite
struct HealthKitMedicationVisionConversionTests {
    @Test("The three medication and vision types convert through one primary non-document output")
    func plansConvert() {
        for type in [HealthKitSourceType.visionPrescription, .medicationDoseEvent, .userAnnotatedMedicationConcept] {
            let plan = HealthKitContentPlan[type]
            #expect(!plan.outputs.isEmpty, "\(type)")
            #expect(plan.outputs.count == 1, "\(type)")
            #expect(plan.outputs[0].artifactFormatCode == nil, "\(type)")
            #expect(plan.outputs[0].links == [.subject, .studies], "\(type)")
        }
        #expect(HealthKitContentPlan.compileDefects.isEmpty, "\(HealthKitContentPlan.compileDefects)")
        if case .visionPrescription = HealthKitContentPlan[.visionPrescription].route {
        } else {
            Issue.record("vision prescription has no converting route")
        }
        if case .medicationAdministration = HealthKitContentPlan[.medicationDoseEvent].route {
        } else {
            Issue.record("medication dose event has no converting route")
        }
        if case .medicationStatement = HealthKitContentPlan[.userAnnotatedMedicationConcept].route {
        } else {
            Issue.record("user-annotated medication has no converting route")
        }
    }

    @Test("A glasses prescription converts to a VisionPrescription with a split prism and no prescriber")
    func glassesConvert() async throws {
        let sample = try MedicationVisionFixtures.glasses()
        let exported = try await ExporterFixtures.export(sample)
        let prescription = try #require(exported.graph.resource(VisionPrescription.self, at: exported.identifiers.primaryOutput))
        #expect(prescription.status.value == .active)
        #expect(prescription.prescriber.reference == nil)
        #expect(prescription.prescriber.extension?.contains { $0.url == Canonicals.dataAbsentReason } == true)
        #expect(prescription.lensSpecification.count == 2)
        let right = try #require(prescription.lensSpecification.first { $0.eye.value == .right })
        #expect(right.product.coding?.first?.code?.value?.string == "lens")
        #expect(right.prism?.count == 2)
        #expect(right.prism?.contains { $0.base.value == .up } == true)
        #expect(right.prism?.contains { $0.base.value == .in } == true)
        #expect(right.extension?.contains { $0.url == Canonicals.healthKitLensVertexDistance } == true)
        #expect(right.extension?.contains { $0.url == Canonicals.healthKitLensFarPupillaryDistance } == true)
        #expect(right.extension?.contains { $0.url == Canonicals.healthKitLensNearPupillaryDistance } == true)
        #expect(prescription.extension?.contains { $0.url == Canonicals.healthKitVisionPrescriptionExpiration } == true)
        #expect(prescription.identifier?.contains { $0.fhirRole == .sourceRecord } == true)
        #expect(exported.provenance.target.isEmpty == false)
    }

    @Test("A contacts prescription converts as a contact product")
    func contactsConvert() async throws {
        let exported = try await ExporterFixtures.export(try MedicationVisionFixtures.contacts())
        let prescription = try #require(exported.graph.resource(VisionPrescription.self, at: exported.identifiers.primaryOutput))
        #expect(prescription.lensSpecification.first?.product.coding?.first?.code?.value?.string == "contact")
        #expect(prescription.lensSpecification.first?.brand?.value?.string == "Example")
    }

    @Test("A bare vision prescription without lenses is refused as the wrong shape")
    func bareVisionRefused() async throws {
        let sample = try StoredSampleFixtures.seriesSample(
            HKVisionPrescription.self,
            sampleType: HKObjectType.visionPrescriptionType(),
            facts: GoldenCase.seriesFacts(uuid: 0xF6, duration: 0)
        )
        await #expect(throws: HealthKitConversionError.invalidValue(.visionPrescription, .shapeInvalid)) {
            try await ExporterFixtures.export(sample)
        }
    }

    @Test("A dose event keeps its log status beside an unknown R4 status and names the same concept")
    @available(iOS 26, macOS 26, watchOS 26, *)
    func doseEventConverts() async throws {
        let sample = try MedicationVisionFixtures.doseEvent()
        let exported = try await ExporterFixtures.export(sample)
        let administration = try #require(
            exported.graph.resource(MedicationAdministration.self, at: exported.identifiers.primaryOutput)
        )
        #expect(administration.status.value == .unknown)
        let log = administration.extension?.first { $0.url == Canonicals.healthKitMedicationDoseLogStatus }
        guard case .coding(let coding)? = log?.value else {
            Issue.record("log status is not a coding")
            return
        }
        #expect(coding.code?.value?.string == "taken")
        let schedule = administration.extension?.first { $0.url == Canonicals.healthKitMedicationDoseSchedule }
        #expect(schedule?.extension?.contains { $0.url == "type" } == true)
        #expect(schedule?.extension?.contains { $0.url == "expectedDate" } == true)
        #expect(schedule?.extension?.contains { $0.url == "expectedQuantity" } == true)
        guard case .reference(let medication)? = Optional(administration.medication) else {
            Issue.record("medication is not a reference")
            return
        }
        let identifier = try #require(medication.identifier)
        #expect(try RoledIdentifier(identifier).role == .sourceContext)
        #expect(exported.provenance.target.isEmpty == false)
    }

    @Test("A non-archived medication concept converts to an active MedicationStatement")
    @available(iOS 26, macOS 26, watchOS 26, *)
    func medicationConverts() async throws {
        let record = HealthKitFHIRExporter.Record.userAnnotatedMedication(.init(try MedicationVisionFixtures.medication()))
        let exported = try await ExporterFixtures.export(record)
        let statement = try #require(exported.graph.resource(MedicationStatement.self, at: exported.identifiers.primaryOutput))
        #expect(statement.status.value == .active)
        guard case .codeableConcept(let medication) = statement.medication else {
            Issue.record("medication is not a codeable concept")
            return
        }
        #expect(medication.text?.value?.string == "Ibuprofen")
        #expect(statement.extension?.contains { $0.url == Canonicals.healthKitMedicationNickname } == true)
        #expect(statement.extension?.contains { $0.url == Canonicals.healthKitMedicationHasSchedule } == true)
        #expect(statement.extension?.contains { $0.url == Canonicals.healthKitMedicationGeneralForm } == true)
        let context = statement.identifier?.compactMap { try? RoledIdentifier($0) }.first { $0.role == .sourceContext }
        #expect(context != nil)
    }

    @Test("An archived medication is not admitted")
    @available(iOS 26, macOS 26, watchOS 26, *)
    func archivedMedicationRefused() async throws {
        let record = HealthKitFHIRExporter.Record.userAnnotatedMedication(
            .init(try MedicationVisionFixtures.medication(archived: true))
        )
        await #expect(throws: HealthKitConversionError.notYetConvertible(.userAnnotatedMedicationConcept)) {
            try await ExporterFixtures.export(record)
        }
    }

    @Test("A heart-rate sample is the wrong class for the three converting types")
    func wrongClassRefused() throws {
        let standIn = HKQuantitySample(
            type: HKQuantityType(.heartRate),
            quantity: HKQuantity(unit: .count().unitDivided(by: .minute()), doubleValue: 72),
            start: GoldenFixtures.sampleStart,
            end: GoldenFixtures.sampleStart
        )
        let exporter = try ExporterFixtures.exporter(ExportInputs())
        let request = HealthKitAssembly.Request(instant: GoldenFixtures.conversionInstant, facts: exporter.producer.facts)
        for type in [HealthKitSourceType.visionPrescription, .medicationDoseEvent, .userAnnotatedMedicationConcept] {
            #expect(throws: HealthKitConversionError.invalidValue(type, .shapeInvalid), "\(type)") {
                try exporter.assembly.convert(standIn, plan: HealthKitContentPlan[type], request: request)
            }
        }
    }
}


extension Identifier {
    /// The Grove role this identifier carries, if it carries one.
    fileprivate var fhirRole: GroveIdentifierRole? {
        try? RoledIdentifier(self).role
    }
}

#endif
