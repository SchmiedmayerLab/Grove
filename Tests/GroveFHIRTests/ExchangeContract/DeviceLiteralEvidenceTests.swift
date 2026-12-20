//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import Testing

@testable import GroveFHIRContract

struct DeviceLiteralEvidenceTests {
    private static let host = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-host-device", "0.10.0"
    ]
    private static let application = [
        "org.grovealliance.fhir.healthkit#0.10.0",
        "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-application-device", "0.10.0"
    ]
    private let system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-application-version-type"

    private func raw(_ versions: String, extra: String = "") throws -> LosslessJSONValue {
        try LosslessJSONValue(parsing: Data("{\"resourceType\":\"Device\",\"version\":\(versions)\(extra)}".utf8))
    }

    private func version(_ code: String, value: String = "1") -> String {
        "{\"type\":{\"coding\":[{\"system\":\"\(system)\",\"code\":\"\(code)\"}]},\"value\":\"\(value)\"}"
    }

    private func evidence(_ input: LosslessJSONValue, identity: [String]) throws -> StructuralProfileEvidence {
        try #require(StructuralRuleEvaluator.evaluate(input, profileIdentity: identity))
    }

    @Test
    func hostAggregateAndNamedVersionProveExactTypeAndElementRules() throws {
        let input = try raw("[\(version("os-version"))]")
        let result = try evidence(input, identity: Self.host)
        let types: Set<Int> = [3151, 3173, 3183, 16250, 16274, 16285]
        let elements: Set<Int> = [3146, 3169, 3179, 16245, 16268, 16280]
        let typed = result.findings.filter { types.contains($0.rule.id) }
        let invariant = result.invariantFindings.filter { elements.contains($0.rule.id) }
        #expect(Set(typed.map(\.rule.id)) == types && typed.count == 6)
        #expect(Set(invariant.map(\.rule.id)) == elements && invariant.count == 6)
        let allPassed = typed.allSatisfy { $0.passed && $0.occurrenceCount == 1 } && invariant.allSatisfy { $0.passed }
        #expect(allPassed)
        #expect(invariant.first { $0.rule.id == 16245 }?.occurrenceIndices == [0])
        #expect(invariant.first { $0.rule.id == 16280 }?.occurrenceIndices == [0, 0])
        #expect(typed.first { $0.rule.id == 16285 }?.parentIndices == [0])
        #expect(types.union(elements).isDisjoint(with: result.notApplicableRuleIDs))
        #expect(types.union(elements).isDisjoint(with: result.unresolvedRuleIDs))
        let conditional = try conditionalOccurrenceEvidenceIDs(result, excluding: [])
        #expect(types.union(elements).isSubset(of: conditional))
        let excludingType = try conditionalOccurrenceEvidenceIDs(result, excluding: [3151])
        #expect(!excludingType.contains(3151))
        #expect(elements.isSubset(of: excludingType))
        #expect(!result.complete)
    }

    @Test
    func applicationVersionAndNameReusePhysicalSlicesIncludingMDC() throws {
        let mdc = #"{"type":{"coding":[{"system":"urn:iso:std:iso:11073:10101","code":"531975","display":"MDC_ID_PROD_SPEC_SW"}]},"value":"1"}"#
        let input = try raw("[\(mdc),\(version("build"))]", extra: #", "deviceName":[{"name":"Example","type":"user-friendly-name"}]"#)
        let result = try evidence(input, identity: Self.application)
        let typeIDs: Set<Int> = [3151, 3173, 3183, 3189, 3213, 3224, 3230, 3254, 3265, 3033, 3055, 3061, 3067, 3090, 3097]
        let invariantIDs: Set<Int> = [3146, 3169, 3179, 3184, 3207, 3219, 3225, 3248, 3260, 3027, 3051, 3057, 3062, 3085, 3092]
        #expect(Set(result.findings.filter { typeIDs.contains($0.rule.id) }.map(\.rule.id)) == typeIDs)
        #expect(Set(result.invariantFindings.filter { invariantIDs.contains($0.rule.id) }.map(\.rule.id)) == invariantIDs)
        #expect(result.invariantFindings.first { $0.rule.id == 3219 }?.occurrenceIndices == [0, 0])
        #expect(result.invariantFindings.first { $0.rule.id == 3260 }?.occurrenceIndices == [1, 0])
        #expect(result.findings.first { $0.rule.id == 3151 }?.occurrenceCount == 2)
    }

    @Test
    func malformedOrUnsupportedLiteralDoesNotSupplyPartialTypeProof() throws {
        let valid = version("os-version")
        let controls = [
            valid.replacingOccurrences(of: #""value":"1""#, with: #""value":false"#),
            valid.replacingOccurrences(of: #""value":"1""#, with: #""value":"\u0000""#),
            valid.replacingOccurrences(of: #""value":"1""#, with: #""value":"1","_value":{"id":"annotation"}"#),
            valid.replacingOccurrences(of: #""value":"1""#, with: #""value":"1","component":{"reference":"Device/x"}"#),
            valid.replacingOccurrences(of: "os-version", with: "invalid code"),
            valid.replacingOccurrences(of: system, with: "urn:example:unknown"),
            valid.replacingOccurrences(of: #""code":"os-version""#, with: #""code":"os-version","display":"\u0000""#),
            valid.replacingOccurrences(of: #""code":"os-version""#, with: #""code":"os-version","_code":{"id":"x"}"#)
        ]
        let ids: Set<Int> = [3151, 3173, 3183, 16250, 16274, 16285, 3146, 3169, 3179, 16245, 16268, 16280]
        for control in controls {
            let result = try evidence(raw("[\(control)]"), identity: Self.host)
            let observed = Set(result.findings.map(\.rule.id) + result.invariantFindings.map(\.rule.id))
            #expect(ids.isDisjoint(with: observed))
        }
        let modified = try evidence(raw("[\(valid)]", extra: #", "meta":{"modifierExtension":null}"#), identity: Self.host)
        #expect(ids.isDisjoint(with: Set(modified.findings.map(\.rule.id) + modified.invariantFindings.map(\.rule.id))))
        let absent = try evidence(raw("[]"), identity: Self.host)
        #expect(ids.isDisjoint(with: Set(absent.findings.map(\.rule.id) + absent.invariantFindings.map(\.rule.id))))
    }

    @Test
    func physicalWitnessIsCachedAndIndependentBudgetDefers() throws {
        let input = try raw("[\(version("os-version"))]")
        let object = try #require(input.object?["version"]?.array?.first?.object)
        let path = try #require(AdmissionOccurrencePath().appending(0))
        let located = InheritedInvariantEvaluator.Located(
            indices: path,
            occurrence: .init(index: 0, members: object, hasValue: false, representation: .object, shape: nil, typeCode: "BackboneElement")
        )
        var cache = StructuralRuleEvaluator.DeviceLiteralCache()
        let first = cache.proves(located, kind: .version)
        #expect(first)
        let after = cache.remaining
        let repeated = cache.proves(located, kind: .version)
        #expect(repeated && cache.remaining == after)
        var exhausted = StructuralRuleEvaluator.DeviceLiteralCache()
        exhausted.remaining = 1
        let withheld = exhausted.proves(located, kind: .version)
        #expect(!withheld && exhausted.remaining == 0)
    }
}
