//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Testing

@testable import GroveFHIRContract

struct GeneratedValidationEvidenceTests {
    @Test
    func profileMetadataMatchesPinnedGuide() {
        #expect(GeneratedProfileValidation.guideRevision == "66a22f1f567b31d8dce43b14ddd4713c34cea135")
        #expect(GeneratedProfileValidation.guideVersion == "0.10.0")
        #expect(GeneratedProfileValidation.fhirVersion == "4.0.1")
        #expect(GeneratedProfileValidation.buildProvenanceSHA256 == "817129cce3595c8ed916a995efe4a4007e44d35bdb3cbe582c5f639249e34680")
        #expect(GeneratedProfileValidation.sourceEvidenceSHA256 == "e8b44ce5303143d29835f4eb3398e9115bc2594167a17dbaba4a713590becb11")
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
    func inheritedCoverageAccountsForNewRuleIDs() throws {
        let nestedProfiles = GeneratedProfileValidation.nestedStructuralProfiles
        let inheritedProfiles = GeneratedProfileValidation.inheritedInvariantProfiles
        #expect(Set(nestedProfiles.keys) == Set(inheritedProfiles.keys))
        for (identity, nested) in nestedProfiles {
            let inherited = try #require(inheritedProfiles[identity])
            let ruleIDs = Set(inherited.fields.flatMap { GeneratedProfileValidation.inheritedInvariantFields[$0].checks.map(\.id) })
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
