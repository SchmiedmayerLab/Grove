//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import GroveFHIRContract
import HealthKit
import ModelsR4


/// One output a source type's conversion mints, and how its draft enters the graph.
///
/// A type without slots mints nothing, which is how a retraction knows it has nothing to retract.
@available(iOS 18, macOS 15, watchOS 11, *)
struct HealthKitOutputSlot: Sendable {
    /// The output role its identity extends the source record with.
    let role: String
    /// The output discriminator its identity extends the source record with.
    let discriminator: String
    /// The envelope statements the output carries.
    let links: ExchangeOutputDraft.Links
    /// Whether the output states the primary under `derivedFrom`.
    let derivedFromPrimary: Bool
    /// The registered format of the native artifact a document carries.
    let artifactFormatCode: String?

    /// The one Observation of a measurement, or an ECG's waveform: a primary output linking everything.
    static func primary(role: String, discriminator: String = "single") -> HealthKitOutputSlot {
        HealthKitOutputSlot(
            role: role,
            discriminator: discriminator,
            links: .all,
            derivedFromPrimary: false,
            artifactFormatCode: nil
        )
    }

    /// An Observation derived from the primary, such as an ECG's average heart rate.
    static func derived(role: String, discriminator: String) -> HealthKitOutputSlot {
        HealthKitOutputSlot(
            role: role,
            discriminator: discriminator,
            links: .all,
            derivedFromPrimary: true,
            artifactFormatCode: nil
        )
    }

    /// A structured clinical output: it links its subject and studies, never a gateway, manual entry or recording device.
    static func structured(role: String) -> HealthKitOutputSlot {
        HealthKitOutputSlot(
            role: role,
            discriminator: "single",
            links: [.subject, .studies],
            derivedFromPrimary: false,
            artifactFormatCode: nil
        )
    }

    /// A document carrying a native artifact: it links its subject, recording device and studies, never a gateway or
    /// manual entry.
    static func document(role: String, format: RegisteredRecordingFormat) -> HealthKitOutputSlot {
        HealthKitOutputSlot(
            role: role,
            discriminator: "single",
            links: [.subject, .recordingDevice, .studies],
            derivedFromPrimary: false,
            artifactFormatCode: format.rawValue
        )
    }

    /// The draft of `resource` in this slot.
    func draft(_ resource: ExchangeOutputDraft.Resource) -> ExchangeOutputDraft {
        ExchangeOutputDraft(
            role: role,
            discriminator: discriminator,
            resource: resource,
            links: links,
            derivedFromPrimary: derivedFromPrimary,
            artifactFormatCode: artifactFormatCode
        )
    }
}


/// Everything known about converting one HealthKit source type before any sample arrives, compiled once per process
/// from the generated contracts and ``HealthKitContentRules``.
///
/// Compiling never traps: a rule its contract cannot satisfy refuses its type as not yet convertible and names the
/// mismatch in ``compileDefects``, which CI keeps empty.
@available(iOS 18, macOS 15, watchOS 11, *)
final class HealthKitContentPlan: Sendable {
    /// What a source type converts through. Each payload lives in its own box, so a plan costs only what its route
    /// holds, not the largest route's size.
    indirect enum Route: Sendable {
        /// One Observation, built from the sample.
        case observation(ObservationPlan)
        /// One eating occasion referencing its independently identified nutrient records.
        case food(HealthKitFoodContent)
        /// The ECG waveform and its average heart rate, built from the caller's ECG record; a bare sample is refused.
        case electrocardiogram(HealthKitECGContent)
        /// A recording document, built from the caller's record; a bare sample is refused.
        case recording(DocumentPlan)
        /// A clinical record or CDA document, carried from the sample.
        case clinical(DocumentPlan)
        /// A tracked medication statement, built from the caller's user-annotated medication; a sample is refused.
        case medicationStatement
        /// A logged dose, built from the sample.
        case medicationAdministration
        /// A vision prescription, built from the sample.
        case visionPrescription
        /// Nothing converts: every record of the type is refused with this error.
        case refused(HealthKitConversionError)
    }

    /// Every plan and every defect, compiled on first use.
    private static let compilation = HealthKitContentCompiler.compile()

    /// Every plan, in inventory row order.
    static var all: [HealthKitContentPlan] {
        compilation.plans
    }

    /// One line per rule or contract the compiler could not reconcile, in inventory row order.
    static var compileDefects: [String] {
        compilation.defects
    }

    /// The source type.
    let sourceType: HealthKitSourceType
    /// The type's inventory row, as the public catalog states it.
    let entry: HealthKitCatalog.Entry
    /// What the type converts through.
    let route: Route
    /// The type's statically known output slots, primary first. ECGs and workouts retract their source record as a
    /// whole because a deletion cannot recover their conditional outputs. Empty for a refused type, except a clinical
    /// type on watchOS, which another platform may have emitted and a retraction must still name.
    let outputs: [HealthKitOutputSlot]
    /// The metadata keys of its own the type's content carries, and whether the record also holds its correlation's
    /// members' metadata: only blood pressure's rule reads the members, for the time zone and manual entry.
    let metadata: MetadataRule

    /// The unit binding of a quantity read in its contract's unit, or `nil` for any other type.
    var unitBinding: HealthKitCatalog.UnitBinding? {
        guard case .observation(let observation) = route, case .quantity(_, .unit(let binding)) = observation.value else {
            return nil
        }
        return binding
    }

    /// Why a record the plan's route cannot convert is refused: a refused type's own error, else not yet convertible,
    /// which only a record whose kind the type's rule does not compile to meets.
    var refusal: HealthKitConversionError {
        guard case .refused(let error) = route else {
            return .notYetConvertible(sourceType)
        }
        return error
    }

    /// The plan of `sourceType`.
    init(
        _ sourceType: HealthKitSourceType,
        entry: HealthKitCatalog.Entry,
        route: Route,
        outputs: [HealthKitOutputSlot] = [],
        metadata: MetadataRule = .noContentKeys
    ) {
        self.sourceType = sourceType
        self.entry = entry
        self.route = route
        self.outputs = outputs
        self.metadata = metadata
    }

    /// The plan of a sample's type, or `nil` for a type the inventory does not list: one hashed lookup.
    static func plan(for sample: HKSample) -> HealthKitContentPlan? {
        compilation.byIdentifier[sample.sampleType.identifier]
    }

    /// The plan of a source type. The generator emits one source type per inventory row and the compiler plans every
    /// row, so every type has one.
    static subscript(type: HealthKitSourceType) -> HealthKitContentPlan {
        guard let plan = compilation.byIdentifier[type.rawValue] else {
            preconditionFailure("The HealthKit inventory row for \(type.rawValue) is generated from the same catalog.")
        }
        return plan
    }
}


extension Coding {
    /// A coding of `code` in `system`, with `display` when one is given.
    init(_ code: String, display: String? = nil, system: FHIRPrimitive<FHIRURI>) {
        self.init(code: code.asFHIRStringPrimitive(), display: display?.asFHIRStringPrimitive(), system: system)
    }

    /// A coding of `code` in the CodeSystem `system` names, with `display` when one is given.
    init(_ code: String, display: String? = nil, system: String) {
        self.init(code, display: display, system: FHIRPrimitive(FHIRURI(stringLiteral: system)))
    }

    /// The coding a contract states.
    init(_ contract: CodingContract) {
        self.init(contract.code, display: contract.display, system: contract.system)
    }
}


extension HealthKitSourceType {
    /// The `healthkit-source-type` extension: the exact SDK type as lineage, never claimed as a clinical or document
    /// type coding.
    var lineage: Extension {
        Extension(url: Canonicals.healthKitSourceTypeExtension, value: .code(rawValue.asFHIRStringPrimitive()))
    }
}

#endif
