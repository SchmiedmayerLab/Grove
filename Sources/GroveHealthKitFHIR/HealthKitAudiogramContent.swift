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


/// An audiogram's sensitivity tests, one component each, compiled once against the audiogram panel contract.
///
/// Each component carries the contract's component extension with the test's frequency, ear, conduction method,
/// masking state when the source exposes it, and clamping bounds when the source states any. A test at an ear and
/// frequency the contract codes uses that component's code and states the frequency as the contract fixes it; any
/// other test keeps its exact frequency under a text-only code. Frequencies are compared as whole millihertz, as the
/// panel invariant `healthkit-audiogram-panel-1` compares them.
@available(iOS 18, macOS 15, watchOS 11, *)
struct HealthKitAudiogramContent: Sendable {
    /// The ear a sensitivity test was presented to, spelled as the guide's `healthkit-audiogram-ear` codes.
    enum Ear: String, Hashable, Sendable {
        case left
        case right
    }

    /// An ear and a frequency in whole millihertz.
    struct Coordinate: Hashable, Sendable {
        let ear: Ear
        let millihertz: Int64
    }

    /// A coded component: its code and sensitivity quantity, and the frequency the contract fixes for it.
    private struct CodedComponent: Sendable {
        let template: ComponentTemplate
        let frequency: Decimal
    }

    /// The ear and frequency one contract component fixes, with the frequency's unit.
    private struct FixedCoordinate {
        let coordinate: Coordinate
        let frequency: Decimal
        let system: String
        let code: String
    }

    /// One sensitivity test of the sample at its coordinate, with the frequency as the record states it.
    private struct PlacedReading {
        let coordinate: Coordinate
        let frequency: GroveFHIRDecimal
        let reading: Reading
    }

    /// One sensitivity test as the source states it: the ear, the hearing level in dB, the masking state when the
    /// source exposes it, and the source's clamping bounds in dB.
    struct Reading {
        let ear: Ear
        let sensitivity: Double
        // swiftlint:disable:next discouraged_optional_boolean - An SDK before iOS 18.1 does not expose masking.
        var masked: Bool?
        var lowerBound: Double?
        var upperBound: Double?
    }

    /// One sensitivity point: its frequency in hertz, as the record states it, and its tests.
    struct Point {
        let frequency: GroveFHIRDecimal
        let readings: [Reading]
    }

    /// The URL of the extension every component carries.
    private let extensionURL: String
    /// The coded components, by ear and frequency.
    private let coded: [Coordinate: CodedComponent]
    /// The sensitivity quantity of a component the contract does not code.
    private let sensitivity: QuantityTemplate
    /// The frequency quantity, without a value.
    private let frequency: Quantity

    /// The content of `contract`: every component must fix one ear and one positive frequency in hertz, share the
    /// sensitivity quantity, and name a distinct ear and frequency.
    init(_ contract: MeasurementContract) throws(HealthKitContentDefect) {
        guard let componentExtension = contract.componentExtension else {
            throw HealthKitContentDefect("states no extension for its audiogram components")
        }
        guard let first = contract.components.first, let sensitivity = first.quantity else {
            throw HealthKitContentDefect("states no audiogram sensitivity quantity")
        }
        var coded: [Coordinate: CodedComponent] = [:]
        var units: Set<[String]> = []
        for component in contract.components {
            let fixed = try Self.fixedCoordinate(of: component)
            guard component.quantity == sensitivity, let template = ComponentTemplate(component) else {
                throw HealthKitContentDefect("states audiogram component \(component.id) in another quantity")
            }
            units.insert([fixed.system, fixed.code])
            guard units.count == 1 else {
                throw HealthKitContentDefect("states audiogram frequencies in more than one unit")
            }
            guard coded.updateValue(CodedComponent(template: template, frequency: fixed.frequency), forKey: fixed.coordinate) == nil else {
                throw HealthKitContentDefect("states audiogram ear \(fixed.coordinate.ear.rawValue) at \(fixed.frequency) Hz twice")
            }
        }
        guard units == [[Canonicals.ucumSystem, "Hz"]] else {
            throw HealthKitContentDefect("states audiogram frequencies in a unit other than UCUM Hz")
        }
        extensionURL = componentExtension.url
        self.coded = coded
        self.sensitivity = QuantityTemplate(sensitivity)
        frequency = Quantity(code: "Hz", system: Canonicals.ucum, unit: "Hz")
    }

    /// The whole millihertz of the decimal `hertz`, its value times 1000 truncated as the panel invariant truncates
    /// it, or `nil` for a frequency that is not positive or that no 64-bit integer holds.
    static func millihertz(_ hertz: Decimal) -> Int64? {
        var scaled = hertz * 1000
        var truncated = Decimal()
        NSDecimalRound(&truncated, &scaled, 0, .down)
        guard hertz > 0, truncated < Decimal(Int64.max) else {
            return nil
        }
        return NSDecimalNumber(decimal: truncated).int64Value
    }

    /// The ear and frequency a component fixes.
    private static func fixedCoordinate(of component: ComponentContract) throws(HealthKitContentDefect) -> FixedCoordinate {
        var ear: Ear?
        var frequency: ExtensionValueContract.Value?
        for fixed in component.extensionValues {
            switch (fixed.member, fixed.value) {
            case ("ear", .code(let code)) where ear == nil:
                ear = Ear(rawValue: code)
                guard ear != nil else {
                    throw HealthKitContentDefect("states audiogram component \(component.id) at ear \(code)")
                }
            case ("frequency", .quantity) where frequency == nil:
                frequency = fixed.value
            default:
                throw HealthKitContentDefect("fixes audiogram component \(component.id) member \(fixed.member) unexpectedly")
            }
        }
        guard let ear, case let .quantity(value, system, code)? = frequency, let millihertz = millihertz(value) else {
            throw HealthKitContentDefect("states audiogram component \(component.id) without one ear and positive frequency")
        }
        return FixedCoordinate(coordinate: Coordinate(ear: ear, millihertz: millihertz), frequency: value, system: system, code: code)
    }

    /// The sensitivity tests of one point: each test from iOS 18.1, else the point's ear sensitivities. A conduction
    /// method or side the guide does not name is unsupported.
    private static func readings(_ point: HKAudiogramSensitivityPoint) throws(HealthKitConversionError.ValueFailure) -> [Reading] {
        if #available(iOS 18.1, macOS 15.1, watchOS 11.1, visionOS 2.1, *) {
            return try point.tests.map { test throws(HealthKitConversionError.ValueFailure) in
                guard test.type == .air else {
                    throw .unsupportedValue(test.type.rawValue)
                }
                let ear: Ear
                switch test.side {
                case .left: ear = .left
                case .right: ear = .right
                @unknown default: throw .unsupportedValue(test.side.rawValue)
                }
                return Reading(
                    ear: ear,
                    sensitivity: test.sensitivity.doubleValue(for: .decibelHearingLevel()),
                    masked: test.masked,
                    lowerBound: test.clampingRange?.lowerBound?.doubleValue(for: .decibelHearingLevel()),
                    upperBound: test.clampingRange?.upperBound?.doubleValue(for: .decibelHearingLevel())
                )
            }
        }
        let sides: [(Ear, HKQuantity?)] = [(.left, point.leftEarSensitivity), (.right, point.rightEarSensitivity)]
        return sides.compactMap { ear, value in
            value.map { Reading(ear: ear, sensitivity: $0.doubleValue(for: .decibelHearingLevel()), masked: nil, lowerBound: nil, upperBound: nil) }
        }
    }

    /// Sets the audiogram's components on `observation`, ordered by frequency and then ear, and no value. A frequency
    /// that is not positive and finite is an invalid shape, as ``components(_:)`` states for the rest.
    func apply(to observation: inout Observation, sample: HKAudiogramSample) throws {
        let points = try sample.sensitivityPoints.map { point in
            let hertz = point.frequency.doubleValue(for: .hertz())
            guard let frequency = try? GroveFHIRDecimal(hertz) else {
                throw HealthKitConversionError.ValueFailure.shapeInvalid
            }
            return Point(frequency: frequency, readings: try Self.readings(point))
        }
        observation.component = try components(points)
    }

    /// The components of `points`, ordered by frequency and then ear. No point, a point without a test, a frequency
    /// that is not positive, a second test of one ear at one frequency (by whole millihertz), and a clamping range
    /// whose lower bound is not below its upper bound are an invalid shape.
    func components(_ points: [Point]) throws -> [ObservationComponent] {
        var tests: [PlacedReading] = []
        var coordinates: Set<Coordinate> = []
        for point in points {
            guard let millihertz = Self.millihertz(point.frequency.decimal), !point.readings.isEmpty else {
                throw HealthKitConversionError.ValueFailure.shapeInvalid
            }
            for reading in point.readings {
                let coordinate = Coordinate(ear: reading.ear, millihertz: millihertz)
                guard coordinates.insert(coordinate).inserted else {
                    throw HealthKitConversionError.ValueFailure.shapeInvalid
                }
                tests.append(PlacedReading(coordinate: coordinate, frequency: point.frequency, reading: reading))
            }
        }
        guard !tests.isEmpty else {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        tests.sort { first, second in
            first.coordinate.millihertz != second.coordinate.millihertz
                ? first.coordinate.millihertz < second.coordinate.millihertz
                : first.coordinate.ear.rawValue < second.coordinate.ear.rawValue
        }
        return try tests.map { try component($0.reading, at: $0.coordinate, frequency: $0.frequency) }
    }

    /// The component of one test.
    private func component(_ reading: Reading, at coordinate: Coordinate, frequency exact: GroveFHIRDecimal) throws -> ObservationComponent {
        var component: ObservationComponent
        var frequency = self.frequency
        if let coded = coded[coordinate] {
            component = try coded.template.component(reading.sensitivity)
            frequency.value = FHIRPrimitive(FHIRDecimal(coded.frequency))
        } else {
            frequency.value = exact.primitive
            let label = "Air conduction threshold, \(reading.ear.rawValue) ear, \(exact.lexical) Hz"
            component = ObservationComponent(
                code: CodeableConcept(text: label.asFHIRStringPrimitive()),
                value: .quantity(try sensitivity.quantity(reading.sensitivity))
            )
        }
        var details = [
            Extension(url: "frequency", value: .quantity(frequency)),
            Extension(url: "ear", value: .code(reading.ear.rawValue.asFHIRStringPrimitive())),
            Extension(url: "conduction", value: .code("air"))
        ]
        if let masked = reading.masked {
            details.append(Extension(url: "masked", value: .boolean(FHIRPrimitive(FHIRBool(masked)))))
        }
        if let range = try clampingRange(reading) {
            details.append(Extension(url: "clampingRange", value: .range(range)))
        }
        component.extension = [Extension(extension: details, url: FHIRPrimitive(FHIRURI(stringLiteral: extensionURL)))]
        return component
    }

    /// The source's clamping bounds in the sensitivity quantity, or `nil` when it states none.
    private func clampingRange(_ reading: Reading) throws -> ModelsR4.Range? {
        guard reading.lowerBound != nil || reading.upperBound != nil else {
            return nil
        }
        if let low = reading.lowerBound, let high = reading.upperBound, !(low < high) {
            throw HealthKitConversionError.ValueFailure.shapeInvalid
        }
        return ModelsR4.Range(
            high: try reading.upperBound.map { try sensitivity.quantity($0) },
            low: try reading.lowerBound.map { try sensitivity.quantity($0) }
        )
    }
}

#endif
