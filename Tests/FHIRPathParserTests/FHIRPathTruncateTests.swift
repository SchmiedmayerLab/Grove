//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import FHIRPathParser
@testable import FHIRPathRuntime
import Foundation
import Testing


@Suite
struct FHIRPathTruncateTests {
    private static let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 1_700_000_000), timeZone: FHIRPathCalendar.utc)

    // healthkit-audiogram-panel-1 from the 0.10.0 guide.
    private static let panelRule = """
    component.where(code.coding.where((system = 'http://loinc.org' and code in ('91375-6' | '91374-9' | '89024-4' | '89025-1' | \
    '91379-8' | '91378-0' | '89016-0' | '89017-8' | '91373-1' | '91372-3' | '89018-6' | '89019-4' | '89020-2' | '89021-0' | \
    '89022-8' | '89023-6' | '91377-2' | '91376-4' | '89026-9' | '89027-7' | '89028-5' | \
    '89029-3'))).empty()).select(((extension.where(url = \
    'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url = \
    'frequency').value.value.first() * 1000).truncate().toString()) + '@' + (extension.where(url = \
    'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url = \
    'ear').value.first().toString())).intersect('250000@left' | '250000@right' | '500000@left' | '500000@right' | '750000@left' | \
    '750000@right' | '1000000@left' | '1000000@right' | '1500000@left' | '1500000@right' | '2000000@left' | '2000000@right' | \
    '3000000@left' | '3000000@right' | '4000000@left' | '4000000@right' | '5000000@left' | '5000000@right' | '6000000@left' | \
    '6000000@right' | '8000000@left' | '8000000@right').empty() and component.select(((extension.where(url = \
    'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url = \
    'frequency').value.value.first() * 1000).truncate().toString()) + '@' + (extension.where(url = \
    'https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test').extension.where(url = \
    'ear').value.first().toString())).isDistinct()
    """

    private func evaluate(_ expression: String, focus: [FHIRPathValue] = []) throws -> [FHIRPathValue] {
        try FHIRPathExpression.evaluate(expression: expression, context: .init(focus: focus, clock: Self.clock))
    }

    @Test
    func truncatesTowardZero() throws {
        #expect(try evaluate("101.truncate()") == [.integer(101)])
        #expect(try evaluate("1.99.truncate()") == [.integer(1)])
        #expect(try evaluate("(-1.99).truncate()") == [.integer(-1)])
        #expect(try evaluate("(-0.99).truncate()") == [.integer(0)])
        #expect(try evaluate("{}.truncate()").isEmpty)
        #expect(try evaluate("(-5.5) div 2") == [.decimal(-2)])
        #expect(try evaluate("(-5.5) mod 2") == [.decimal(-1.5)])
    }

    @Test
    func boundsApplyAfterDecimalTruncation() throws {
        #expect(try evaluate("2147483647.99999999.truncate()") == [.integer(2_147_483_647)])
        #expect(try evaluate("(-2147483648.99999999).truncate()") == [.integer(-2_147_483_648)])
        #expect(try evaluate("2147483648.0.truncate()").isEmpty)
        #expect(try evaluate("(-2147483649.1).truncate()").isEmpty)
        #expect(try evaluate("truncate()", focus: [.integer(Int.max)]).isEmpty)
        #expect(try evaluate("truncate()", focus: [.decimal(.greatestFiniteMagnitude)]).isEmpty)
    }

    @Test(arguments: ["(1 | 2).truncate()", "'1'.truncate()", "true.truncate()", "(1 'Hz').truncate()"])
    func rejectsInvalidInput(expression: String) throws {
        do {
            _ = try evaluate(expression)
            Issue.record("Expected a singleton numeric input")
        } catch FHIRPathEvaluationError.typeMismatch {
        }
    }

    @Test
    func arityCheckedBeforeEmptyInput() throws {
        do {
            _ = try evaluate("{}.truncate(1)")
            Issue.record("Expected zero arguments")
        } catch FHIRPathEvaluationError.malformedExpression {
        }
    }

    @Test
    func audiogramPanel() throws {
        let catalog = component("250", code: "91375-6")
        let custom = component("251.0009")
        #expect(try panel([catalog, custom]) == [.boolean(true)])
        #expect(try panel([component("250.0009")]) == [.boolean(false)])
        #expect(try panel([custom, component("251.0001")]) == [.boolean(false)])
        #expect(try panel([custom, component("251.0011")]) == [.boolean(true)])
    }

    private func component(_ frequency: String, code: String = "custom") -> String {
        """
        {"code":{"coding":[{"system":"http://loinc.org","code":"\(code)"}]},
         "extension":[{"url":"https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test",
         "extension":[{"url":"frequency","valueQuantity":{"value":\(frequency),"system":"http://unitsofmeasure.org","code":"Hz"}},
                      {"url":"ear","valueCode":"left"},{"url":"conduction","valueCode":"air"}]}]}
        """
    }

    private func panel(_ components: [String]) throws -> [FHIRPathValue] {
        let json = """
        {"resourceType":"Observation","component":[\(components.joined(separator: ","))]}
        """
        let resource = FHIRPathValue.object(try FHIRPathNode(jsonData: Data(json.utf8)))
        return try evaluate(Self.panelRule, focus: [resource])
    }
}
