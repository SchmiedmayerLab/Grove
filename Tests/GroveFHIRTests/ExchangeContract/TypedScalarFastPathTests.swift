//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Testing

@testable import GroveFHIRContract

struct TypedScalarFastPathTests {
    @Test
    func exactClaimModes() {
        typealias Validator = ScalarObservationProfileValidation
        func selected(_ values: [LosslessJSONValue]) -> Validator.Adapter? {
            Validator.claim(in: ["meta": .object(["profile": .array(values)])])?.1
        }
        let facts = Validator.heartRateFacts
        for (claim, profile) in ScalarObservationProfile.supported {
            let mobile = LosslessJSONValue.string(claim)
            #expect(selected([mobile]) == .mobile)
            let withings = !profile.facts.withingsSourceCodes.isEmpty && profile.facts.withingsProvider != nil
                && profile.facts.withingsSourceType != nil
            let adapters: [(String, Validator.Adapter?)] = [
                (facts.healthKitProfile, profile.facts.healthKitSourceCodes.isEmpty ? nil : .healthKit),
                (facts.withingsProfile, withings ? .withings : nil)
            ]
            for (name, expected) in adapters {
                #expect(selected([mobile, .string(name)]) == expected)
                #expect(selected([.string(name), mobile]) == expected)
            }
            for invalid in [[mobile, mobile], [mobile, .null], [mobile, .string("other")], [mobile, mobile, mobile]] {
                #expect(selected(invalid) == nil)
            }
        }
    }

    @Test
    func emptyAndUnsupportedFieldsKeepTheirDiagnosticOrder() throws {
        let profile = try #require(ScalarObservationProfile.supported[ScalarObservationProfileValidation.heartRateFacts.mobileProfile])
        var validation = ScalarObservationProfileValidation(profile: profile, requiredCodeSets: [:])
        validation.checkMembers(
            ["z": .null, "c": .object([:]), "b": .array([]), "a": .string(""), "n": .number("0"), "f": .boolean(false), "x": .string("ok")],
            allowed: ["a", "b", "f", "n"],
            location: "Observation"
        )
        #expect(validation.errors.map(\.location) == ["Observation.a", "Observation.b", "Observation.c", "Observation.z"])
        #expect(validation.unresolved.map(\.location) == ["Observation.c", "Observation.x", "Observation.z"])
    }
}
