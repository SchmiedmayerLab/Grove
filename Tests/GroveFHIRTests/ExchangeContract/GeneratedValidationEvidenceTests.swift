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
        #expect(GeneratedProfileValidation.guideRevision == "3466af3753033fd6bad0a3c91534f45d23af7c83")
        #expect(GeneratedProfileValidation.guideVersion == "0.10.0")
        #expect(GeneratedProfileValidation.fhirVersion == "4.0.1")
        #expect(GeneratedProfileValidation.buildProvenanceSHA256 == "2614ec1ad4ca7c886a26235b3512ac5be246d729bef252a0a2d497828f94037b")
        #expect(GeneratedProfileValidation.sourceEvidenceSHA256 == "915d637149197ba92e444ebf89825173909f286e3090ff7650990f6e1fc31ade")
        let coverage = "1831999ce1263617d0374da74879161e65166330aa8069831fa25ff93b1a7915"
        #expect(GeneratedProfileValidation.coverageSHA256 == coverage)
        #expect(GeneratedProfileValidation.activeConversionCoverage == coverage)
        #expect(BundleRuleAttributionCatalog.inventorySHA256 == coverage)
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
