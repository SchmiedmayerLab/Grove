//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
@testable import GroveQuestionnaire
@testable import GroveQuestionnaireFHIR
@testable import GroveQuestionnaireUI
import ModelsR4
import Testing


/// The sheet names the item whose enablement cannot be decided, also when no page is shown.
@Suite
struct UndecidedEnablementSheetTests {
    private static func responses(expression: String) throws -> QuestionnaireResponses {
        let url = "http://hl7.org/fhir/uv/sdc/StructureDefinition/sdc-questionnaire-enableWhenExpression"
        let resource: [String: Any] = [
            "resourceType": "Questionnaire", "url": "https://example.org/Questionnaire/undecided", "version": "1.0.0",
            "status": "active", "language": "en-US",
            "item": [
                [
                    "linkId": "only", "type": "boolean", "text": "Only question",
                    "extension": [
                        ["url": url, "valueExpression": ["language": "text/fhirpath", "expression": expression]] as [String: Any]
                    ]
                ] as [String: Any]
            ]
        ]
        let decoded = try JSONDecoder().decode(ModelsR4.Questionnaire.self, from: JSONSerialization.data(withJSONObject: resource))
        return QuestionnaireResponses(questionnaire: try GroveQuestionnaire.Questionnaire(decoded, clock: questionnaireResponseTestClock))
    }

    /// A form whose only item has an expression that fails shows no page and explains which item keeps it from completing;
    /// a form whose only item is disabled has nothing to explain.
    @Test
    @MainActor
    func aFormWithoutAPageNamesTheUndecidedItem() throws {
        let undecided = try Self.responses(expression: "%resource.item.notAFunction()")
        let section = try #require(undecided.questionnaire.sections.first)
        #expect(!undecided.rendersContent(in: section))
        let explanation = QuestionnaireSheet.undecidedExplanation(for: undecided, in: "en-US")
        #expect(explanation?.contains("Only question") == true)
        let disabled = try Self.responses(expression: "false")
        #expect(!disabled.rendersContent(in: try #require(disabled.questionnaire.sections.first)))
        let none = QuestionnaireSheet.undecidedExplanation(for: disabled, in: "en-US")
        #expect(none == nil)
    }
}
