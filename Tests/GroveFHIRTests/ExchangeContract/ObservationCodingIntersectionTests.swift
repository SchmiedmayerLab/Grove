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

struct ObservationCodingIntersectionTests {
    private static let primary = #"{"system": "http://loinc.org", "code": "8867-4"}"#

    private func observation(rootCoding: String, componentCoding: String) -> String {
        let component = """
            {"code":{"coding":[\(componentCoding)]},"valueQuantity":{"value":70,"system":"http://unitsofmeasure.org","code":"/min"}}
            """
        return WearableProfileValidatorTests.mobile
            .replacingOccurrences(of: Self.primary, with: rootCoding)
            .replacingOccurrences(of: #""status": "final","#, with: "\"component\":[\(component)],\"status\":\"final\",")
    }

    private func validate(_ text: String) -> ProfileValidationResult {
        WearableProfileValidator.validate(observationJSON: Data(text.utf8))
    }

    @Test
    func exactFullCodingIntersectionRejectsValuedObservation() {
        for coding in [Self.primary, #"{"system": "http://loinc.org", "code": "8867-4", "display": "Heart rate"}"#] {
            let result = validate(observation(rootCoding: coding, componentCoding: coding))
            #expect(result.outcome == .invalid)
            #expect(result.diagnostics.contains { $0.code == "obs-7" && $0.location == "Observation.component[0].code" })
        }
    }

    @Test
    func differingDisplayAndUnexecutedCodingFieldsDoNotEstablishIntersection() {
        let display = #"{"system": "http://loinc.org", "code": "8867-4", "display": "Heart rate"}"#
        let different = validate(observation(rootCoding: Self.primary, componentCoding: display))
        #expect(different.outcome == .indeterminate)
        #expect(!different.diagnostics.contains { $0.code == "obs-7" })

        for coding in [
            #"{"system": "http://loinc.org", "code": "8867-4", "version": "example"}"#,
            #"{"system": "http://loinc.org", "code": "8867-4", "userSelected": true}"#
        ] {
            let result = validate(observation(rootCoding: coding, componentCoding: coding))
            #expect(result.outcome == .indeterminate)
            #expect(result.diagnostics.contains { $0.code == "profile.obs-7-coverage" })
            #expect(!result.diagnostics.contains { $0.code == "obs-7" })
        }
    }

    @Test
    func canonicallyEquivalentByteDistinctCodesDoNotIntersect() {
        let exact = #"{"system":"https://grovealliance.org/fhir/healthkit/CodeSystem/healthkit-metadata-key","code":"HKMetadataKeyHeartRateMotionContext"}"#
        let alias = exact.replacingOccurrences(of: "HKMetadataKey", with: "H\u{212A}MetadataKey")
        #expect(!exact.utf8.elementsEqual(alias.utf8))
        for (rootCoding, componentCoding) in [(alias, exact), (exact, alias)] {
            let text = observation(rootCoding: Self.primary + "," + rootCoding, componentCoding: componentCoding)
            let result = validate(text)
            #expect(result.outcome == .indeterminate)
            #expect(!result.diagnostics.contains { $0.code == "obs-7" })
        }
    }
}
