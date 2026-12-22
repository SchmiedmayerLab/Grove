//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing

@testable import GroveFHIRContract

struct GeneratedValidationEvidenceTests {
    @Test
    func profileMetadataMatchesPinnedGuide() {
        #expect(GeneratedProfileValidation.guideRevision == "67cdc0bbd97b6881a185a9847279a149b3be6df8")
        #expect(GeneratedProfileValidation.guideVersion == "0.10.0")
        #expect(GeneratedProfileValidation.fhirVersion == "4.0.1")
        #expect(GeneratedProfileValidation.buildProvenanceSHA256 == "6ede820675f73d38b75b8efb9c1a2664ba54f48f40c9ce192a3d04cd844f3e32")
        #expect(GeneratedProfileValidation.sourceEvidenceSHA256 == "b8e5eb699b4ad84d382f9da5c38247fe159e4f47070afa342bb3e786991c2371")
        #expect(!GeneratedProfileValidation.nativeAdmissionQualified)
    }

    @Test
    func emptyOccurrenceRosterMatchesPinnedProjection() {
        #expect(
            GeneratedProfileValidation.emptyOccurrenceRosterSHA256
                == "615440aa0c741fdac768c1fc9e1b637b58f2cffa2469aa597b963aa80d928d10"
        )
    }

    @Test
    func timezoneMetadataMatchesPinnedCatalog() {
        #expect(GeneratedTimezoneRules.edition == "2026f")
        #expect(GeneratedTimezoneRules.catalogSHA256 == "12160c96042b426076b03c261abcd36b81f446c586d21181e5ffac7a48ef14a2")
        #expect(GeneratedTimezoneRules.wheelSHA256 == "0a10eec6e13ef16b627fabed9a5f2ba61a62b1c67f327305f4e7e412a70b4aec")
    }

    @Test
    func invariantExpressionsMatchGeneratedDigests() throws {
        for rule in GeneratedStaticMobileObservationInvariants.rules {
            let canonical = try JSONSerialization.jsonObject(with: Data(rule.canonicalRule.utf8))
            let value = try #require((canonical as? [String: Any])?["value"] as? [String: Any])
            let expression = try #require(value["expression"] as? String)
            let digest = SHA256.hash(data: Data(expression.utf8)).map { String(format: "%02x", $0) }.joined()
            #expect(digest == rule.expressionSHA256, "Rule \(rule.id)")
        }
    }

    @Test
    func inheritedCoverageAccountsForNewRuleIDs() throws {
        let nestedProfiles = GeneratedProfileValidation.nestedStructuralProfiles
        let inheritedProfiles = GeneratedProfileValidation.inheritedInvariantProfiles
        #expect(Set(nestedProfiles.keys) == Set(inheritedProfiles.keys))
        for (identity, nested) in nestedProfiles {
            let inherited = try #require(inheritedProfiles[identity])
            let ruleIDs = Set(inherited.fields.flatMap { GeneratedProfileValidation.inheritedInvariantFields[$0].checks.map(\.id) })
                .union((GeneratedProfileValidation.componentFixedCodes[identity] ?? []).map(\.rule.id))
            #expect(nested.unmappedRuleCount == inherited.unmappedRuleCount + ruleIDs.count, "\(identity)")
        }
    }

    @Test
    func generatedHeartRateContractMatchesPinnedGuide() {
        let facts = GeneratedProfileValidation.heartRate
        #expect(facts.code == .init(system: "http://loinc.org", code: "8867-4"))
        #expect(facts.quantitySystem == "http://unitsofmeasure.org")
        #expect(facts.quantityCode == "/min")
        #expect(facts.imposedProfiles == ["http://hl7.org/fhir/StructureDefinition/heartrate"])
        #expect(facts.healthKitHeartRateSourceCodes == ["HKQuantityTypeIdentifierHeartRate"])
        #expect(facts.withingsHeartRateSourceCodes == ["withings/getmeas:11"])
    }
}
