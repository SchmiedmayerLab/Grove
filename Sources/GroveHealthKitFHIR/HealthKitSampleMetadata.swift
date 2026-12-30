//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)

import Foundation
import GroveFHIRContract
import HealthKit
import ModelsR4


/// The metadata keys a source type's own content carries, and whether its record holds its correlation's members'
/// metadata. The keys every path can carry (the time zone, manual entry, the sync pair and the device keys) are carried as
/// the graph's outputs and recording Device show. Source-sample keys can also be preserved in the typed metadata
/// extension; unrepresented keys remain observable omissions.
@available(iOS 18, macOS 15, watchOS 11, *)
struct MetadataRule: Sendable {
    /// The rule of a type whose content reads no metadata key of its own.
    static let noContentKeys = MetadataRule(contentFields: [])
    /// The rule of a food correlation: every object it contains is a record of its own, which carries the object's metadata.
    static let separateMembers = MetadataRule(contentFields: [], membersAreRecords: true)

    /// The keys the type's content carries when stated, each read where the content reads it: whether protection was
    /// used, a metadata component, an ECG's algorithm version.
    let contentFields: [HealthKitConversionError.MetadataField]
    /// Whether the metadata of the correlation's members (`HKCorrelation.objects`) belongs to the record: they state
    /// its time zone and manual entry where the correlation states none. Only blood pressure's rule reads members; a
    /// food correlation's objects are records of their own.
    let readsMembers: Bool
    /// Whether each of the correlation's members is converted to a record of its own, so that the correlation's record
    /// withholds nothing of theirs.
    let membersAreRecords: Bool

    /// The rule of a type whose content carries `contentFields`, reading its members' metadata when `readsMembers`.
    init(contentFields: [HealthKitConversionError.MetadataField], readsMembers: Bool = false, membersAreRecords: Bool = false) {
        self.contentFields = contentFields
        self.readsMembers = readsMembers
        self.membersAreRecords = membersAreRecords
    }
}


/// One metadata key a source type states as an Observation component: its code and either its coded values or quantity unit.
@available(iOS 18, macOS 15, watchOS 11, *)
struct MetadataComponentRule: Sendable {
    /// How the metadata value is read.
    enum Reading: Sendable {
        /// A number, else nothing: an absent or non-numeric value states no component.
        case optionalInteger
        /// A number: an absent or non-numeric value is missing.
        case requiredInteger
        /// A Boolean: an absent value is missing, any other value unsupported.
        case requiredBoolean
        /// A quantity in the contract's unit; an absent or non-quantity value states no component.
        case optionalQuantity(QuantityTemplate, HealthKitCatalog.UnitBinding)
    }

    /// `HKMetadataKeyHeartRateMotionContext`, stated when HealthKit states it.
    static let heartRateMotionContext = MetadataComponentRule(
        field: .heartRateMotionContext,
        reading: .optionalInteger,
        display: "Heart Rate Motion Context",
        vocabulary: .heartRateMotionContext
    )

    /// `HKMetadataKeyInsulinDeliveryReason`, which every insulin delivery states.
    static let insulinDeliveryReason = MetadataComponentRule(
        field: .insulinDeliveryReason,
        reading: .requiredInteger,
        display: "Insulin Delivery Reason",
        vocabulary: .insulinDeliveryReason
    )

    /// The metadata field read.
    let field: HealthKitConversionError.MetadataField
    /// How it is read.
    let reading: Reading
    /// The component's code.
    let code: CodeableConcept
    /// The component value of each admitted metadata value; a Boolean reads as 1 when true and 0 when false.
    let values: [Int: CodeableConcept]

    /// A component coded by the metadata key itself in the adapter's metadata-key CodeSystem.
    private init(field: HealthKitConversionError.MetadataField, reading: Reading, display: String, vocabulary: MetadataVocabulary) {
        let code = Coding(field.key, display: display, system: Canonicals.healthKitMetadataKey)
        self.init(
            field: field,
            reading: reading,
            code: CodeableConcept(coding: [code]),
            values: vocabulary.codings.mapValues { CodeableConcept(coding: [$0]) }
        )
    }

    /// A component of the given code and values.
    private init(field: HealthKitConversionError.MetadataField, reading: Reading, code: CodeableConcept, values: [Int: CodeableConcept]) {
        self.field = field
        self.reading = reading
        self.code = code
        self.values = values
    }

    /// `HKMetadataKeyMenstrualCycleStart`, which every menstrual flow states, as the contract's cycle-start component.
    static func menstrualCycleStart(_ contract: MeasurementContract) throws(HealthKitContentDefect) -> MetadataComponentRule {
        guard let component = contract.components.first(where: { $0.id == "cycleStart" }),
              let system = component.resultCodeSystem else {
            throw HealthKitContentDefect("states no coded cycleStart component")
        }
        let started = try component.resultCodes.concept("cycle-start", system: system)
        let notStarted = try component.resultCodes.concept("not-cycle-start", system: system)
        return MetadataComponentRule(
            field: .menstrualCycleStart,
            reading: .requiredBoolean,
            code: CodeableConcept(coding: [Coding(component.code, system: component.system)]),
            values: [1: started, 0: notStarted]
        )
    }

    /// A notification's configured threshold, in the measurement contract's quantity unit.
    static func threshold(_ contract: MeasurementContract, field: HealthKitConversionError.MetadataField) throws(HealthKitContentDefect) -> Self {
        let threshold = try contract.quantityComponent("threshold")
        return Self(
            field: field,
            reading: .optionalQuantity(threshold.template.quantity, try threshold.quantity.binding()),
            code: threshold.template.code,
            values: [:]
        )
    }

    /// The component the sample's metadata states, or `nil` when an optional value is absent.
    func component(_ metadata: HealthKitSampleMetadata) throws(HealthKitConversionError.ValueFailure) -> ObservationComponent? {
        let stated = metadata.values[field.key]
        let raw: Int
        switch reading {
        case let .optionalQuantity(template, binding):
            return try quantityComponent(stated, template: template, binding: binding)
        case .optionalInteger:
            guard let number = stated as? NSNumber else {
                return nil
            }
            raw = number.intValue
        case .requiredInteger:
            guard let number = stated as? NSNumber else {
                throw .requiredMetadataMissing(field)
            }
            raw = number.intValue
        case .requiredBoolean:
            switch stated {
            case nil:
                throw .requiredMetadataMissing(field)
            case let flag as Bool:
                raw = flag ? 1 : 0
            case .some:
                throw .unsupportedMetadataValue(field)
            }
        }
        guard let value = values[raw] else {
            throw .unsupportedMetadataValue(field)
        }
        return ObservationComponent(code: code, value: .codeableConcept(value))
    }

    private func quantityComponent(
        _ stated: Any?,
        template: QuantityTemplate,
        binding: HealthKitCatalog.UnitBinding
    ) throws(HealthKitConversionError.ValueFailure) -> ObservationComponent? {
        guard let quantity = stated as? HKQuantity else {
            return nil
        }
        guard quantity.is(compatibleWith: binding.unit) else {
            throw .invalidMetadataValue(field)
        }
        do {
            return ObservationComponent(code: code, value: .quantity(try template.quantity(quantity.doubleValue(for: binding.unit))))
        } catch let failure as HealthKitConversionError.ValueFailure {
            throw failure
        } catch {
            throw .invalidMetadataValue(field)
        }
    }
}


/// One sample's metadata, bridged from HealthKit once and read by every step of its conversion.
///
/// Building it never fails: each value is read, and refused, where the conversion reads it, so the failures keep
/// their order. Which keys the graph withholds is known once its outputs are drafted (``withheldKeys(in:)``).
///
/// A blood-pressure correlation's record also holds its members' metadata: the correlation's own time zone and
/// manual-entry flag decide when it states them; otherwise the members state the zone every member naming one names,
/// and manual entry only when every member states it.
@available(iOS 18, macOS 15, watchOS 11, *)
struct HealthKitSampleMetadata: Sendable {
    // NOTE: `values`, `memberValues`, and `containedValues` are all `nonisolated(unsafe)`.
    // this is in fact safe, as the `Any` values contained within the 3 properties are
    // all coming from HKObject.metadata dictionaries, which only allow certain types
    // (NSString, NSNumber, NSDate, and HKQuantity) all of which are Sendable.
    
    /// The sample's metadata, empty when it states none.
    nonisolated(unsafe) let values: [String: Any]
    /// The metadata of each member of the correlation, in no particular order; empty unless the rule reads members.
    nonisolated(unsafe) let memberValues: [[String: Any]]
    /// The metadata of each object the sample contains that states some: a correlation's objects unless they are records
    /// of their own, a workout's events and activities, and each activity's events. Only the withheld keys read it; a blood-pressure correlation's
    /// zone and manual entry read ``memberValues``.
    nonisolated(unsafe) let containedValues: [[String: Any]]
    /// Whether the record states manual entry: `HKMetadataKeyWasUserEntered` is explicitly `true` on the sample or,
    /// when the sample states no Boolean, on each of its members, of which there is at least one.
    let wasUserEntered: Bool
    /// The keys the type's own content carries when stated.
    private let contentFields: [HealthKitConversionError.MetadataField]

    /// Whether the effective time has a named zone: the sample names one, valid or not, or its members agree on one.
    var statesTimeZone: Bool {
        values[HKMetadataKeyTimeZone] != nil || (try? memberTimeZone()) != nil
    }

    /// The metadata of `sample` under `rule`: the keys its type's content carries, and whether its members' metadata
    /// belongs to its record.
    init(_ sample: HKSample, rule: MetadataRule) {
        values = sample.metadata ?? [:]
        let members = rule.readsMembers ? (sample as? HKCorrelation)?.objects : nil
        memberValues = members?.map { $0.metadata ?? [:] } ?? []
        containedValues = rule.membersAreRecords ? [] : Self.containedMetadata(of: sample)
        wasUserEntered = switch values[HKMetadataKeyWasUserEntered] {
        case let stated as Bool:
            stated
        default:
            !memberValues.isEmpty && memberValues.allSatisfy { ($0[HKMetadataKeyWasUserEntered] as? Bool) == true }
        }
        contentFields = rule.contentFields
    }

    /// Empty metadata of a record that is no sample.
    init(empty rule: MetadataRule) {
        values = [:]
        memberValues = []
        containedValues = []
        wasUserEntered = false
        contentFields = rule.contentFields
    }

    /// The metadata of each object `sample` contains that states some; a sample of any other class contains none.
    private static func containedMetadata(of sample: HKSample) -> [[String: Any]] {
        switch sample {
        case let correlation as HKCorrelation:
            return correlation.objects.compactMap(\.metadata)
        case let workout as HKWorkout:
            let activities = workout.workoutActivities
            let events = (workout.workoutEvents ?? []) + activities.flatMap(\.workoutEvents)
            return events.compactMap(\.metadata) + activities.compactMap(\.metadata)
        default:
            return []
        }
    }

    /// The zone a name in `metadata` names, or `nil` when it names none; a name that is not a known zone is unsupported.
    private static func timeZone(in metadata: [String: Any]) throws(HealthKitConversionError.ValueFailure) -> TimeZone? {
        switch metadata[HKMetadataKeyTimeZone] {
        case nil:
            return nil
        case let identifier as String:
            guard let zone = TimeZone(identifier: identifier) else {
                throw .unsupportedMetadataValue(.timeZone)
            }
            return zone
        case .some:
            throw .unsupportedMetadataValue(.timeZone)
        }
    }

    /// The time zone the effective time is stated in: the sample's, else its members' agreed one, else `nil`.
    func timeZone() throws(HealthKitConversionError.ValueFailure) -> TimeZone? {
        guard values[HKMetadataKeyTimeZone] == nil else {
            return try Self.timeZone(in: values)
        }
        return try memberTimeZone()
    }

    /// The zone every member naming one names, by identifier, so an alias disagrees; `nil` when none names one or
    /// they disagree. Every member's name is checked, so the outcome does not depend on their order.
    private func memberTimeZone() throws(HealthKitConversionError.ValueFailure) -> TimeZone? {
        let zones = try memberValues.map { metadata throws(HealthKitConversionError.ValueFailure) in
            try Self.timeZone(in: metadata)
        }
        .compactMap(\.self)
        return Set(zones.map(\.identifier)).count == 1 ? zones.first : nil
    }
}


// MARK: - Withheld keys

@available(iOS 18, macOS 15, watchOS 11, *)
extension HealthKitSampleMetadata {
    /// The record's metadata as its conversion reads it: the sample's own, plus, where a blood-pressure correlation
    /// states no such key, the zone its members agree on (by identifier, as the effective time names it) and manual
    /// entry when every member states it.
    private var recordValues: [String: Any] {
        guard !memberValues.isEmpty else {
            return values
        }
        var record = values
        if record[HKMetadataKeyTimeZone] == nil, let zone = try? memberTimeZone() {
            record[HKMetadataKeyTimeZone] = zone.identifier
        }
        if record[HKMetadataKeyWasUserEntered] == nil, wasUserEntered {
            record[HKMetadataKeyWasUserEntered] = true
        }
        return record
    }

    /// Every key of `record` that `carried` lacks, and every key a `contained` object states, each once and sorted.
    ///
    /// A record value never represents a contained object's, not even an equal one under the same key: a contained value
    /// counts as represented only where a clinical mapping incorporates it (healthkit mapping.md, withheld metadata), and
    /// the caller leaves those out. Manual entry stated `false` is never withheld, as the guide represents it by omission
    /// (healthkit mapping.md: "omission means the converter does not know the capture mode").
    static func withheldKeys(record: [String: Any], contained: [[String: Any]], carried: [String: Any]) -> [String] {
        var withheld = Set(record.keys.filter { carried[$0] == nil })
        for metadata in contained {
            for (key, value) in metadata where !(key == HKMetadataKeyWasUserEntered && (value as? Bool) == false) {
                withheld.insert(key)
            }
        }
        return withheld.sorted()
    }

    /// The keys the sample, or an object it contains, carried that the graph's `outputs` and the `device` they reference do
    /// not represent, each once and sorted. The outputs are final but for the envelope: they state the record's entry
    /// method and writer record.
    ///
    /// A key is carried only through the representation the guide publishes for it, on an output that has that
    /// representation, or the typed metadata extension on its source output.
    /// A blood-pressure member's zone or manual entry that the record takes, because the correlation states none,
    /// is carried as the record's own would be. A device key in `omittedDeviceKeys`, whose fact the device policy
    /// omits, is never withheld. A key in `sourceKeys` is carried by the conversion Provenance's source entity.
    func withheldKeys(
        in outputs: [ExchangeOutputDraft],
        device: RecordingDevice?,
        omittedDeviceKeys: Set<String> = [],
        sourceKeys: Set<String> = [],
        preservedSampleKeys: Set<String> = [],
        excludedSampleKeys: Set<String> = []
    ) -> [String] {
        guard !values.isEmpty || !containedValues.isEmpty else {
            return []
        }
        let carried = recordValues.filter { key, value in
            sourceKeys.contains(key) || carries(key, value: value, in: outputs, device: device)
        }
        // A blood-pressure member's zone and manual entry count only toward the record's, as the rules above define,
        // so neither is withheld from the member (healthkit mapping.md, Blood-pressure correlation objects).
        let contained = (memberValues.isEmpty ? containedValues : containedValues.map { metadata in
            metadata.filter { key, _ in key != HKMetadataKeyTimeZone && key != HKMetadataKeyWasUserEntered }
        }).map { metadata in
            omittedDeviceKeys.isEmpty ? metadata : metadata.filter { key, _ in !omittedDeviceKeys.contains(key) }
        }
        // Generic metadata represents only its owner. It cannot make a same-named contained value disappear.
        // A key the extension preserves or the metadata policy excludes is not withheld. The sync pair is never generic
        // metadata, so an output without the writer record withholds it under every metadata policy.
        let own = values.filter { key, _ in
            HealthKitContract.metadataExcludedKeys.contains(key)
                || !(preservedSampleKeys.contains(key) || excludedSampleKeys.contains(key) || omittedDeviceKeys.contains(key))
        }
        return Self.withheldKeys(record: own, contained: contained, carried: carried)
    }

    /// Source-sample values without a faithful representation in the mapped content or supporting graph.
    /// Conflicting device metadata remains here; a preferred HKDevice value cannot represent a different source value.
    /// A device key in `omittedDeviceKeys`, whose fact the device policy omits, is not among them, and neither is a key in
    /// `sourceKeys`, which the conversion Provenance's source entity carries.
    func unmappedValues(
        in outputs: [ExchangeOutputDraft],
        device: RecordingDevice?,
        omittedDeviceKeys: Set<String> = [],
        sourceKeys: Set<String> = []
    ) -> [String: Any] {
        values.filter { key, value in
            guard !omittedDeviceKeys.contains(key), !sourceKeys.contains(key) else {
                return false
            }
            // The writer-record identity, its version and the readable sync identifier alone represent the sync pair.
            guard !HealthKitContract.metadataExcludedKeys.contains(key) else {
                return false
            }
            // Absence of manual-entry coding cannot distinguish an explicit false from missing source metadata.
            if key == HKMetadataKeyWasUserEntered, (value as? Bool) == false {
                return true
            }
            return !carries(key, value: value, in: outputs, device: device)
        }
    }

    /// Whether a blood-pressure correlation or one of its members states manual entry `true` that `outputs` do not
    /// state as the manual-entry recording method: the record as a whole does not establish it (healthkit mapping.md,
    /// Blood-pressure correlation objects).
    func omitsStatedManualEntry(in outputs: [ExchangeOutputDraft]) -> Bool {
        guard !memberValues.isEmpty, !outputs.contains(where: \.statesManualEntry) else {
            return false
        }
        return ([values] + memberValues).contains { ($0[HKMetadataKeyWasUserEntered] as? Bool) == true }
    }

    /// Whether `outputs` and the recording `device` represent the sample's `value` for `key`:
    /// - the sync pair as the writer-record identity and version, which the primary states only for an attributable
    ///   writer (healthkit profiles.fsh, healthkit-writer-record-1);
    /// - manual entry, `false` by omission and `true` as an Observation's manual-entry recording method;
    /// - the time zone as a `timezone` extension on an Observation's effective time or a recording document's source period;
    /// - a device key as the very value the recording Device states in the element the guide gives it;
    /// - a key of the type's own content when its reader accepts the value.
    private func carries(_ key: String, value: Any, in outputs: [ExchangeOutputDraft], device: RecordingDevice?) -> Bool {
        switch key {
        case HKMetadataKeySyncIdentifier, HKMetadataKeySyncVersion:
            return outputs.first?.writerRecord != nil
        case HKMetadataKeyWasUserEntered:
            guard let entered = value as? Bool else {
                return false
            }
            return !entered || outputs.contains(where: \.statesManualEntry)
        case HKMetadataKeyTimeZone:
            return outputs.contains(where: \.namesMeasurementZone)
        case HKMetadataKeyDeviceSerialNumber, HKMetadataKeyDeviceName, HKMetadataKeyDeviceManufacturerName,
            HKMetadataKeyUDIDeviceIdentifier, HKMetadataKeyUDIProductionIdentifier:
            guard let stated = value as? String, outputs.contains(where: { $0.links.contains(.recordingDevice) }) else {
                return false
            }
            return device?.statedFact(forMetadataKey: key) == stated
        default:
            return contentFields.contains { $0.key == key && $0.readerAccepts(value) }
        }
    }
}


extension ExchangeOutputDraft {
    /// Whether the output is an Observation stating the manual-entry recording method.
    fileprivate var statesManualEntry: Bool {
        if case .observation = resource { links.contains(.manualEntry) && wasUserEntered } else { false }
    }

    /// Whether the output names the zone of its measurement time in a `timezone` extension.
    fileprivate var namesMeasurementZone: Bool {
        switch resource {
        case .observation(let observation):
            switch observation.effective {
            case .dateTime(let instant): instant.namesZone
            case .period(let period): period.start?.namesZone == true || period.end?.namesZone == true
            case .instant, .timing, nil: false
            }
        case .document(let document):
            document.context?.period?.start?.namesZone == true || document.context?.period?.end?.namesZone == true
        case .medicationAdministration(let administration):
            switch administration.effective {
            case .dateTime(let instant): instant.namesZone
            case .period(let period): period.start?.namesZone == true || period.end?.namesZone == true
            }
        case .visionPrescription(let prescription):
            prescription.created.namesZone || prescription.dateWritten.namesZone
        case .medicationStatement:
            false
        }
    }
}


extension FHIRPrimitive<DateTime> {
    /// Whether the date-time names its zone in a `timezone` extension.
    fileprivate var namesZone: Bool {
        self.extension?.contains { $0.url == Canonicals.timezone } == true
    }
}

#endif
