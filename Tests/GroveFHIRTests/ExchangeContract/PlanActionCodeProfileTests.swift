//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct PlanActionCodeProfileTests {
    @Test
    func generatedR4PlanProfileAttributesRecursiveBindingAndPhysicalPath() throws {
        let identity = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/PlanDefinition", "4.0.1"]
        let raw = Data(#"{"resourceType":"PlanDefinition","action":[{"priority":"routine","action":[{"priority":"Urgent","relatedAction":[{"relationship":"after-end"}]}]}]}"#.utf8)
        let written = try LosslessJSONValue(parsing: raw)
        let evidence = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: identity))
        let priority = try #require(evidence.findings.first { $0.ruleID == 24885 })
        #expect(priority.field == "action.priority")
        #expect(priority.occurrences.map(\.parentIndices) == [[], [0]])
        #expect(priority.occurrences.map(\.membership) == [.member, .nonmember])
        let relationship = try #require(evidence.findings.first { $0.ruleID == 24993 })
        #expect(relationship.field == "action.relatedAction.relationship")
        #expect(relationship.occurrences.map(\.parentIndices) == [[0, 0]])
        #expect(relationship.occurrences.map(\.index) == [0])
        #expect(relationship.occurrences.map(\.membership) == [.member])
        #expect(!evidence.complete)
        #expect(try LosslessJSONValue(parsing: raw) == written)
    }
}
