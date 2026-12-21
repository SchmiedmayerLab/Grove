//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct DocumentRelationshipProfileTests {
    @Test
    func generatedProfilesAttributeOriginalRelationshipBinding() throws {
        let identities = [
            ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/DocumentReference", "4.0.1"],
            ["org.grovealliance.fhir.clinical-records#0.10.0", "https://grovealliance.org/fhir/clinical-records/StructureDefinition/grove-clinical-record-attachment", "0.10.0"],
            ["org.grovealliance.fhir.healthkit#0.10.0", "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-clinical-record-attachment", "0.10.0"]
        ]
        let raw = Data(#"{"resourceType":"DocumentReference","relatesTo":[{"code":"appends"},{"code":"Appends"}]}"#.utf8)
        let value = try LosslessJSONValue(parsing: raw)
        for identity in identities {
            let evidence = try #require(RequiredBindingEvaluator.evaluate(value, profileIdentity: identity))
            let finding = try #require(evidence.findings.first { $0.ruleID == 302 })
            #expect(finding.field == "relatesTo.code")
            #expect(finding.occurrences.map(\.index) == [0, 1])
            #expect(finding.occurrences.map(\.membership) == [.member, .nonmember])
            #expect(!evidence.unresolvedRuleIDs.contains(302))
            #expect(!evidence.complete)
        }
        #expect(try LosslessJSONValue(parsing: raw) == value)
    }
}
