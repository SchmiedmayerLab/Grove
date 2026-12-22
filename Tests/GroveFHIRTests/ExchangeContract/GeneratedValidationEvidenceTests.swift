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
        #expect(GeneratedProfileValidation.guideRevision == "c8ef98700840a3895dd80f6d8b11a073e31199b7")
        #expect(GeneratedProfileValidation.guideVersion == "0.10.0")
        #expect(GeneratedProfileValidation.fhirVersion == "4.0.1")
        #expect(GeneratedProfileValidation.buildProvenanceSHA256 == "093c6802ac13e70ab3ebd5a2e253f06b4412bbae1049fabfddf72176b56a6e5f")
        #expect(GeneratedProfileValidation.sourceEvidenceSHA256 == "bbb085360b074b2a8a912908a9b74a1ef0b18b29caa59c220f42311a09050cba")
        #expect(!GeneratedProfileValidation.nativeAdmissionQualified)
    }

    @Test
    func sourcePrecisionMatchesProviderCatalog() {
        #expect(ProviderContract.sourcePrecisionAdapters == ["google-health-api", "oura", "withings"])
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
            #expect(nested.effectiveRuleCount == inherited.effectiveRuleCount, "\(identity)")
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
