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

struct InheritedInvariantEvaluatorTests {
    private let questionnaire = [
        "org.grovealliance.fhir.questionnaire#0.10.0",
        "https://grovealliance.org/fhir/questionnaire/StructureDefinition/grove-questionnaire",
        "0.10.0"
    ]
    private let heartRate = [
        "org.grovealliance.fhir.mobile#0.10.0",
        "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate",
        "0.10.0"
    ]

    private func evaluate(_ json: String, profile: [String]) throws -> StructuralProfileEvidence {
        let received = try LosslessJSONValue(parsing: Data(json.utf8))
        return try #require(StructuralRuleEvaluator.evaluate(received, profileIdentity: profile))
    }

    private func rule(
        _ path: [String],
        predicate: InheritedInvariantEvaluator.Predicate,
        profile: [String],
        sliceURL: String? = nil,
        choiceType: String? = nil,
        identifierRole: String? = nil
    ) throws -> Int {
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[profile])
        let fields = definition.fields.map { GeneratedProfileValidation.inheritedInvariantFields[$0] }
        let members = GeneratedProfileValidation.inheritedInvariantMembers
        let field = try #require(fields.first { field in
            let role = field.identifierSliceBindingField.flatMap {
                GeneratedProfileValidation.requiredBindingFields[$0].identifierSlice?.name
            }
            return role == identifierRole && field.sliceURL == sliceURL && field.choiceType == choiceType
                && (field.parents + [field.target]).map { members[$0].logical } == path
        })
        return try #require(field.checks.first { $0.predicate == predicate }).id
    }

    @Test
    func namedBloodPressureComponentsPreserveIndicesAndDeferAmbiguousSelection() throws {
        let profile = [
            heartRate[0], "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-blood-pressure", heartRate[2]
        ]
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[profile])
        var valueRules: [String: Int] = [:]
        for fieldIndex in definition.fields {
            let field = GeneratedProfileValidation.inheritedInvariantFields[fieldIndex]
            guard let selection = field.component,
                  GeneratedProfileValidation.inheritedInvariantMembers[field.target].choice else {
                continue
            }
            let plan = GeneratedProfileValidation.inheritedComponentPartitions[selection.partition]
            valueRules[plan.patterns[selection.pattern].code] = try #require(field.checks.first).id
        }
        let systolic = try #require(valueRules["8480-6"])
        let diastolic = try #require(valueRules["8462-4"])
        let matches = try evaluate(
            #"""
            {"resourceType":"Observation","component":[
                {"code":{"coding":[{"system":"http://loinc.org","code":"other"}]}},
                {"code":{"coding":[{"system":"http://loinc.org","code":"8462-4"}]},"valueQuantity":{"value":80}},
                {"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]},"valueQuantity":{"id":"only"}}
            ]}
            """#,
            profile: profile
        )
        let findings = matches.invariantFindings.filter { [systolic, diastolic].contains($0.rule.id) }
        #expect(findings.first { $0.rule.id == systolic }?.occurrenceIndices == [2, 0])
        #expect(findings.first { $0.rule.id == systolic }?.passed == false)
        #expect(findings.first { $0.rule.id == diastolic }?.occurrenceIndices == [1, 0])
        #expect(findings.first { $0.rule.id == diastolic }?.passed == true)

        let selected = #"{"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]},"valueQuantity":{"value":120}}"#
        for sibling in [
            #"{"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"},{"system":"http://loinc.org","code":"8462-4"}]}}"#,
            #"{"code":{"coding":[{"system":"http://LOINC.org","code":"8462-4"}]}}"#,
            #"{"code":{"coding":[{"system":"http://loinc.org","code":"8462-4"}]},"_code":{"id":"unknown"}}"#,
            #"{"code":{"coding":[{"system":"http://loinc.org","code":"8462-4"}]},"valueQuantity":{"_modifierExtension":[]}}"#,
            #"{"code":{"coding":[{"system":"http://loinc.org","code":"8462-4"}]},"valueQuantity":{"value":80},"valueString":"80"}"#,
            #"{"code":{"coding":[{"system":"http://loinc.org","code":"8462-4"}]},"valueQuantity":{"value":80,"system":"https:///path"}}"#
        ] {
            let result = try evaluate(#"{"resourceType":"Observation","component":[\#(selected),\#(sibling)]}"#, profile: profile)
            #expect(Set([systolic, diastolic]).isSubset(of: result.unresolvedRuleIDs))
            #expect(!result.invariantFindings.contains { [systolic, diastolic].contains($0.rule.id) })
            #expect(Set([16452, 16549]).isSubset(of: result.unresolvedRuleIDs))
            #expect(!result.findings.contains { [16452, 16549].contains($0.rule.id) })
        }
    }

    @Test
    func namedPressureQuantityFixedCodesUsePhysicalIndices() throws {
        let profile = [
            heartRate[0], "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-blood-pressure", heartRate[2]
        ]
        for code in ["mm[Hg]", "kg"] {
            let result = try evaluate(
                #"""
                {"resourceType":"Observation","component":[
                    {"code":{"coding":[{"system":"http://loinc.org","code":"other"}]},"valueQuantity":{"code":"kg"}},
                    {"code":{"coding":[{"system":"http://loinc.org","code":"8462-4"}]},"valueQuantity":{"code":"mm[Hg]"}},
                    {"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]},"valueQuantity":{"code":"\#(code)"}}
                ]}
                """#,
                profile: profile
            )
            let systolic = try #require(result.findings.first { $0.rule.id == 16452 })
            let diastolic = try #require(result.findings.first { $0.rule.id == 16549 })
            #expect(systolic.passed == (code == "mm[Hg]"))
            #expect(systolic.parentIndices == [2, 0])
            #expect(systolic.failedOccurrenceIndices == (code == "mm[Hg]" ? [] : [0]))
            #expect(diastolic.passed)
            #expect(diastolic.parentIndices == [1, 0])
        }
    }

    @Test(arguments: [
        ("", true),
        (#","valueString":"120""#, false),
        (#","valueQuantity":{"value":120}"#, false),
        (#","valueQuantity":{"code":"mm[Hg]","_code":{"id":"tag"}}"#, false),
        (#","valueQuantity":{"_code":{"id":"tag"}}"#, false),
        (#","valueQuantity":{"code":null}"#, false),
        (#","valueQuantity":{"code":"mm[Hg] "}"#, false),
        (#","valueQuantity":{"code":"[unsupported]"}"#, false),
        (#","valueQuantity":{"code":"mm[Hg]"},"valueString":"120""#, false),
        (#","valueQuantity":{"code":"mm[Hg]","modifierExtension":[]}"#, false),
        (#","valueQuantity":{"code":"mm[Hg]","unknown":true}"#, false)
    ])
    func fixedPressureCodeDefersUnprovedQuantity(_ suffix: String, absent: Bool) throws {
        let profile = [
            heartRate[0], "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-blood-pressure", heartRate[2]
        ]
        let result = try evaluate(
            #"{"resourceType":"Observation","component":[{"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]}\#(suffix)}]}"#,
            profile: profile
        )
        #expect(!result.findings.contains { $0.rule.id == 16452 })
        #expect(result.notApplicableRuleIDs.contains(16452) == absent)
        #expect(result.unresolvedRuleIDs.contains(16452) == !absent)
    }

    @Test
    func unknownQuantityChildDefersComponentDescendantEvidence() throws {
        let profile = [
            heartRate[0], "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-blood-pressure", heartRate[2]
        ]
        let definition = try #require(GeneratedProfileValidation.inheritedInvariantProfiles[profile])
        let fields = definition.fields.map { GeneratedProfileValidation.inheritedInvariantFields[$0] }
        let value = try #require(fields.first { field in
            guard let selection = field.component else {
                return false
            }
            let plan = GeneratedProfileValidation.inheritedComponentPartitions[selection.partition]
            return plan.patterns[selection.pattern].code == "8480-6"
                && GeneratedProfileValidation.inheritedInvariantMembers[field.target].logical == "value"
                && field.parents.count == 2
        })
        let id = try #require(value.checks.first).id
        for extra in ["", #","unknown":true"#, #","system":"http://bad-.example""#] {
            let result = try evaluate(
                #"""
                {"resourceType":"Observation","component":[
                    {"code":{"coding":[{"system":"http://loinc.org","code":"8480-6"}]},"valueQuantity":{"value":120\#(extra)}}
                ]}
                """#,
                profile: profile
            )
            let finding = result.invariantFindings.first { $0.rule.id == id }
            if extra.isEmpty {
                #expect(finding?.passed == true)
            } else {
                #expect(finding == nil)
                #expect(result.unresolvedRuleIDs.contains(id))
            }
        }
    }

    @Test
    func pinnedMDCSystemSelectsGeneratedHealthKitECGVoltageComponent() throws {
        let profile = [
            "org.grovealliance.fhir.healthkit#0.10.0",
            "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-ecg-observation",
            "0.10.0"
        ]
        let voltage = 13492
        let voltageCode = 13516
        let mdc = "urn:iso:std:iso:11073:10101"
        let ucum = "http://unitsofmeasure.org"
        for (system, originSystem) in [(mdc, ucum), ("urn:iso:std:iso:11073:10102", ucum), (mdc.uppercased(), ucum), (mdc, "https:///path")] {
            let result = try evaluate(
                #"""
                {"resourceType":"Observation","component":[
                    {"code":{"coding":[{"system":"\#(system)","code":"131329"}]},
                     "valueSampledData":{"origin":{"value":0,"system":"\#(originSystem)","code":"mV"},
                                        "period":2,"dimensions":1,"data":"0 1"}}
                ]}
                """#,
                profile: profile
            )
            let finding = result.invariantFindings.first { $0.rule.id == voltageCode }
            if system == mdc && originSystem == ucum {
                #expect(finding?.passed == true)
                #expect(finding?.occurrenceIndices == [0, 0])
                #expect(result.invariantFindings.contains { $0.rule.id == voltage && $0.passed && $0.occurrenceIndices == [0] })
            } else {
                #expect(finding == nil)
                #expect(result.unresolvedRuleIDs.contains(voltageCode))
            }
        }
        let concept = try LosslessJSONValue(parsing: Data(
            #"{"coding":[{"system":"urn:iso:std:iso:11073:10101","code":"131329"}]}"#.utf8
        ))
        #expect(RequiredBindingEvaluator.LiteralConcept.read(concept) == nil)
    }

    @Test
    func unknownSingleCodingDefersOnlyClosedComponentMembership() {
        let known = RequiredBindingEvaluator.LiteralConcept(system: "http://loinc.org", code: "8480-6")
        let other = RequiredBindingEvaluator.LiteralConcept(system: "http://loinc.org", code: "8462-4")
        let open = InheritedInvariantEvaluator.ComponentPartition(closed: false, shape: 0, patterns: [known])
        let closed = InheritedInvariantEvaluator.ComponentPartition(closed: true, shape: 0, patterns: [known])
        #expect(open.membership(other, selected: 0) == .nonmember)
        #expect(closed.membership(other, selected: 0) == .unresolved)
        #expect(closed.membership(known, selected: 0) == .member)
    }

    @Test
    func primitivePairOccurrencesDistinguishValueIDAndExtension() throws {
        let id = try rule(["subjectType"], predicate: .element, profile: questionnaire)
        let result = try evaluate(
            #"""
            {"resourceType":"Questionnaire","subjectType":["Patient",null,null],
             "_subjectType":[null,{"id":"only"},{"extension":[{"url":"https://example.org/extension","valueCode":"yes"}]}]}
            """#,
            profile: questionnaire
        )
        let findings = result.invariantFindings.filter { $0.rule.id == id }
        #expect(findings.map(\.occurrenceIndices) == [[0], [1], [2]])
        #expect(findings.map(\.passed) == [true, false, true])
        let fingerprint = "7904c138a4fbbf91f5f4d2af2cb4dbfa9e255ee5b451df8015107750af72c46c"
        #expect(Set(findings.map(\.rule.fingerprint)) == [fingerprint])

        let nested = try rule(["subjectType", "extension"], predicate: .extensionXOR, profile: questionnaire)
        let extensionFindings = result.invariantFindings.filter { $0.rule.id == nested }
        #expect(extensionFindings.map(\.occurrenceIndices) == [[2, 0]])
        #expect(extensionFindings.map(\.passed) == [true])

        for invalid in [
            #"{"resourceType":"Questionnaire","subjectType":["Patient",null],"_subjectType":[{"id":"one"}]}"#,
            #"{"resourceType":"Questionnaire","subjectType":["Patient",null],"_subjectType":[null,null]}"#,
            #"{"resourceType":"Questionnaire","subjectType":["Patient"],"_subjectType":[{"unknown":"x"}]}"#
        ] {
            let deferred = try evaluate(invalid, profile: questionnaire)
            #expect(deferred.unresolvedRuleIDs.contains(id))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == id })
        }
    }

    @Test
    func primitiveExtensionModifierDefersTheWholeField() throws {
        let singular = #"{"resourceType":"Questionnaire","_title":{"extension":[{"url":"urn:example:x","modifierExtension":[{"url":"urn:example:m"}]}]}}"#
        let repeated = """
            {"resourceType":"Questionnaire","subjectType":["Patient",null],"_subjectType":[null,
                {"extension":[{"url":"urn:example:x","modifierExtension":[{"url":"urn:example:m"}]}]}]}
            """
        for (field, json) in [("title", singular), ("subjectType", repeated)] {
            let id = try rule([field], predicate: .element, profile: questionnaire)
            let evidence = try evaluate(json, profile: questionnaire)
            #expect(evidence.unresolvedRuleIDs.filter { $0 == id }.count == 1)
            #expect(!evidence.notApplicableRuleIDs.contains(id))
            #expect(!evidence.invariantFindings.contains { $0.rule.id == id })
            #expect(!evidence.findings.contains { $0.rule.id == id })
        }
    }

    @Test
    func optionalPrimitiveAndComplexChoiceHaveActualElementOutcomes() throws {
        let title = try rule(["title"], predicate: .element, profile: questionnaire)
        let absent = try evaluate(#"{"resourceType":"Questionnaire"}"#, profile: questionnaire)
        #expect(absent.notApplicableRuleIDs.contains(title))
        #expect(!absent.invariantFindings.contains { $0.rule.id == title })
        let idOnly = try evaluate(#"{"resourceType":"Questionnaire","_title":{"id":"only"}}"#, profile: questionnaire)
        #expect(idOnly.invariantFindings.first { $0.rule.id == title }?.passed == false)

        let code = try rule(["code"], predicate: .element, profile: heartRate)
        let value = try rule(["value"], predicate: .element, profile: heartRate)
        let complex = try evaluate(#"{"resourceType":"Observation","code":{"id":"only"},"valueQuantity":{}}"#, profile: heartRate)
        #expect(complex.invariantFindings.first { $0.rule.id == code }?.passed == false)
        #expect(complex.invariantFindings.first { $0.rule.id == value }?.passed == false)
        let positive = try evaluate(#"{"resourceType":"Observation","code":{"text":"Heart rate"},"valueQuantity":{"value":72}}"#, profile: heartRate)
        #expect(positive.invariantFindings.first { $0.rule.id == code }?.passed == true)
        #expect(positive.invariantFindings.first { $0.rule.id == value }?.passed == true)
        let wrongChoice = try evaluate(#"{"resourceType":"Observation","valueString":"unsupported"}"#, profile: heartRate)
        #expect(wrongChoice.unresolvedRuleIDs.contains(value))
        #expect(!wrongChoice.invariantFindings.contains { $0.rule.id == value })
    }

    @Test
    func extensionXORUsesLogicalChoiceAndChildPresence() throws {
        let id = try rule(["extension"], predicate: .extensionXOR, profile: heartRate)
        let text = """
            {"resourceType":"Observation","extension":[
              {"url":"https://example.org/a","extension":[{"url":"https://example.org/child","valueCode":"yes"}]},
              {"url":"https://example.org/b","valueCode":"yes"},
              {"url":"https://example.org/c","extension":[{"url":"https://example.org/child","valueCode":"yes"}],"_valueCode":{"id":"only"}},
              {"url":"https://example.org/d"},
              {"url":"https://example.org/e","_valueCode":{"extension":[{"url":"https://example.org/child","valueCode":"yes"}]}}
            ]}
            """
        let result = try evaluate(text, profile: heartRate)
        let findings = result.invariantFindings.filter { $0.rule.id == id }
        #expect(findings.map(\.occurrenceIndices) == [[0], [1], [2], [3], [4]])
        #expect(findings.map(\.passed) == [true, true, false, false, true])
        let timestamp = try evaluate(
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","valueDateTime":"2026-12-21T03:00:00Z"}]}"#,
            profile: heartRate
        )
        #expect(timestamp.invariantFindings.first { $0.rule.id == id }?.passed == true)
        for invalid in [
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","valueCode":"yes"},{"url":"https://example.org/b","valueCode":"x","valueString":"y"}]}"#,
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","valueCode":"yes","_valueCode":[{"id":"malformed"}]}]}"#,
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","valueUnknown":"x"}]}"#,
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","valueDateTime":"2026-02-30T03:00:00Z"}]}"#,
            #"{"resourceType":"Observation","extension":[{"url":"https://example.org/a","extension":[null]}]}"#
        ] {
            let deferred = try evaluate(invalid, profile: heartRate)
            #expect(deferred.unresolvedRuleIDs.contains(id))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == id })
        }
    }

    @Test
    func nestedExtensionsKeepDistinctParentIndices() throws {
        let id = try rule(["item", "extension"], predicate: .extensionXOR, profile: questionnaire)
        let result = try evaluate(
            #"""
            {"resourceType":"Questionnaire","item":[
              {"linkId":"a","extension":[{"url":"https://example.org/a","valueCode":"yes"}]},
              {"linkId":"b","extension":[{"url":"https://example.org/b"}]}]}
            """#,
            profile: questionnaire
        )
        let outcomes = result.invariantFindings.filter { $0.rule.id == id }
        #expect(outcomes.map(\.occurrenceIndices) == [[0, 0], [1, 0]])
        #expect(outcomes.map(\.passed) == [true, false])
        let missing = try evaluate(#"{"resourceType":"Questionnaire"}"#, profile: questionnaire)
        #expect(missing.notApplicableRuleIDs.contains(id))
        #expect(!missing.invariantFindings.contains { $0.rule.id == id })
    }

    @Test
    func extensionURLSliceKeepsPhysicalIndicesAndRefusesUncertainAttribution() throws {
        let url = "http://hl7.org/fhir/StructureDefinition/questionnaire-hidden"
        let ruleID = try rule(["item", "extension"], predicate: .extensionXOR, profile: questionnaire, sliceURL: url)
        let result = try evaluate(
            #"""
            {"resourceType":"Questionnaire","item":[
              {"linkId":"a","extension":[{"url":"https://example.org/other","valueCode":"yes"},
                {"url":"http://hl7.org/fhir/StructureDefinition/questionnaire-hidden","valueBoolean":true}]},
              {"linkId":"b","extension":[{"url":"http://hl7.org/fhir/StructureDefinition/questionnaire-hidden"}]},
              {"linkId":"c","extension":[{"url":"http://hl7.org/fhir/StructureDefinition/Questionnaire-hidden","valueBoolean":true}]}
            ]}
            """#,
            profile: questionnaire
        )
        let findings = result.invariantFindings.filter { $0.rule.id == ruleID }
        #expect(findings.map(\.occurrenceIndices) == [[0, 1], [1, 0]])
        #expect(findings.map(\.passed) == [true, false])
        #expect(Set(findings.map(\.rule.fingerprint)).count == 1)

        let absent = try evaluate(
            #"""
            {"resourceType":"Questionnaire","item":[{"linkId":"a","extension":[{"url":"https://example.org/other","valueCode":"yes"}]}]}
            """#,
            profile: questionnaire
        )
        #expect(absent.notApplicableRuleIDs.contains(ruleID))
        #expect(!absent.invariantFindings.contains { $0.rule.id == ruleID })

        for ambiguous in [
            #"{"valueCode":"yes"}"#,
            #"{"url":"https://"}"#,
            #"{"url":"https://."}"#,
            #"{"url":"https://example.org/other","_url":{"id":"annotation"}}"#,
            #"{"url":"https://example.org/%"}"#
        ] {
            let text = """
                {"resourceType":"Questionnaire","item":[{"linkId":"a","extension":[
                {"url":"\(url)","valueBoolean":true},\(ambiguous)]}]}
                """
            let deferred = try evaluate(text, profile: questionnaire)
            #expect(deferred.unresolvedRuleIDs.contains(ruleID))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == ruleID })
        }
    }

    @Test
    func effectiveChoiceSelectsTheTypedAncestorAndItsTimezoneSlice() throws {
        let timezone = "http://hl7.org/fhir/StructureDefinition/timezone"
        let date = try rule(["effective"], predicate: .element, profile: heartRate, choiceType: "dateTime")
        let period = try rule(["effective"], predicate: .element, profile: heartRate, choiceType: "Period")
        let slice = try rule(
            ["effective", "start", "extension"],
            predicate: .extensionXOR,
            profile: heartRate,
            sliceURL: timezone,
            choiceType: "Period"
        )
        let periodRecord = try evaluate(
            #"""
            {"resourceType":"Observation","effectivePeriod":{"_start":{"extension":[
                {"url":"https://example.org/other","valueCode":"yes"},
                {"url":"http://hl7.org/fhir/StructureDefinition/timezone","valueCode":"UTC"}]}}}
            """#,
            profile: heartRate
        )
        let findings = periodRecord.invariantFindings.filter { $0.rule.id == slice }
        #expect(findings.map(\.occurrenceIndices) == [[0, 0, 1]])
        #expect(findings.map(\.passed) == [true])
        #expect(periodRecord.invariantFindings.first { $0.rule.id == period }?.passed == true)
        #expect(periodRecord.notApplicableRuleIDs.contains(date))

        let dateRecord = try evaluate(
            #"{"resourceType":"Observation","_effectiveDateTime":{"id":"only"}}"#,
            profile: heartRate
        )
        #expect(dateRecord.invariantFindings.first { $0.rule.id == date }?.passed == false)
        #expect(dateRecord.notApplicableRuleIDs.contains(period))
        #expect(dateRecord.notApplicableRuleIDs.contains(slice))

        let fraction = String(repeating: "0", count: 4_100) + "1"
        let exact = try evaluate(
            #"{"resourceType":"Observation","effectiveDateTime":"2026-12-03T10:00:00.\#(fraction)+02:00"}"#,
            profile: heartRate
        )
        #expect(exact.invariantFindings.first { $0.rule.id == date }?.passed == true)
        #expect(exact.notApplicableRuleIDs.contains(period))
        #expect(exact.notApplicableRuleIDs.contains(slice))

        for input in [
            #"{"effectivePeriod":{},"_effectiveDateTime":{"id":"competing"}}"#,
            #"{"effectiveTiming":{}}"#,
            #"{"effectivePeriod":{"modifierExtension":[]}}"#,
            #"""
            {"effectivePeriod":{"_start":{"extension":[
                {"url":"http://hl7.org/fhir/StructureDefinition/timezone","valueCode":"UTC"},
                {"url":"https://example.org/other","modifierExtension":[]}]}}}
            """#,
            #"{"effectiveDateTime":"2026-12-03"}"#,
            #"{"effectiveDateTime":"2026-12-03T10:00:00+14:01"}"#
        ] {
            let resource = #"{"resourceType":"Observation","# + input.dropFirst()
            let deferred = try evaluate(resource, profile: heartRate)
            #expect(deferred.unresolvedRuleIDs.contains(slice))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == slice })
            #expect(!deferred.notApplicableRuleIDs.contains(slice))
        }
    }

    @Test
    func periodOnlyProfileDefersAnExcludedChoiceArm() throws {
        let profile = [
            "org.grovealliance.fhir.mobile#0.10.0",
            "https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-step-count",
            "0.10.0"
        ]
        let period = try rule(["effective"], predicate: .element, profile: profile, choiceType: "Period")
        let excluded = try evaluate(
            #"{"resourceType":"Observation","_effectiveDateTime":{"id":"excluded"}}"#,
            profile: profile
        )
        #expect(excluded.unresolvedRuleIDs.contains(period))
        #expect(!excluded.notApplicableRuleIDs.contains(period))
        #expect(!excluded.invariantFindings.contains { $0.rule.id == period })
    }

    @Test(.enabled(
        if: FileManager.default.fileExists(
            atPath: groveFHIRRoot.appendingPathComponent("questionnaire/fixtures/validator/valid/questionnaire.json").path
        ),
        "Requires the pinned guide Questionnaire fixture"
    ))
    func pinnedGuideFixtureUsesActualPrimitiveAndExtensionOccurrences() throws {
        let fixture = groveFHIRRoot.appendingPathComponent("questionnaire/fixtures/validator/valid/questionnaire.json")
        let bytes = try Data(contentsOf: fixture)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "4ce7b49d27e0d314cd724af6b5b0747b51a8211d626dcd6204bb69816e4abce8")
        let written = try LosslessJSONValue(parsing: bytes)
        let evidence = try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: questionnaire))
        let title = try rule(["title"], predicate: .element, profile: questionnaire)
        let extensionRule = try rule(["extension"], predicate: .extensionXOR, profile: questionnaire)
        #expect(evidence.invariantFindings.first { $0.rule.id == title }?.passed == true)
        #expect(evidence.invariantFindings.first { $0.rule.id == extensionRule }?.passed == true)
    }
}

extension InheritedInvariantEvaluatorTests {
    private static var identifierFixture: URL? {
        ProcessInfo.processInfo.environment["GROVE_PROFILE_VALIDATOR_ASSETS"].map {
            URL(fileURLWithPath: $0).appendingPathComponent(
                "cache/org.grovealliance.fhir.mobile#0.10.0/package/examples/Observation-GroveMobileWriterRecordIdentityExample.json"
            )
        }
    }

    @Test(.enabled(
        if: InheritedInvariantEvaluatorTests.identifierFixture.map { FileManager.default.fileExists(atPath: $0.path) } ?? false,
        "Requires the pinned guide package example"
    ))
    func pinnedIdentifierFixtureUsesExactRoleIndices() throws {
        let fixture = try #require(Self.identifierFixture)
        let bytes = try Data(contentsOf: fixture)
        #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            == "285451359d50f138699e9a7183b9526809008e1c4c5301efb73fd8e779ea49a4")
        let written = try LosslessJSONValue(parsing: bytes)
        let evidence = try #require(StructuralRuleEvaluator.evaluate(written, profileIdentity: heartRate))
        for (index, role) in ["sourceRecord", "sourceOutput", "writerRecord"].enumerated() {
            for path in [["identifier"], ["identifier", "type"], ["identifier", "system"], ["identifier", "value"]] {
                let id = try rule(path, predicate: .element, profile: heartRate, identifierRole: role)
                let findings = evidence.invariantFindings.filter { $0.rule.id == id }
                #expect(findings.map(\.occurrenceIndices) == [path.count == 1 ? [index] : [index, 0]])
                #expect(findings.map(\.passed) == [true])
            }
            let use = try rule(["identifier", "use"], predicate: .element, profile: heartRate, identifierRole: role)
            #expect(evidence.notApplicableRuleIDs.contains(use))
        }
    }

    @Test
    func identifierSliceSharesSelectionAndKeepsOriginalOccurrences() throws {
        let use = try rule(["identifier", "use"], predicate: .element, profile: heartRate, identifierRole: "sourceRecord")
        let root = try rule(["identifier"], predicate: .element, profile: heartRate, identifierRole: "sourceRecord")
        let period = try rule(["identifier", "period"], predicate: .element, profile: heartRate, identifierRole: "sourceRecord")
        let system = "https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"
        let json = """
            {"resourceType":"Observation","identifier":[
              {"type":{"coding":[{"system":"\(system)","code":"source-output"}]},"use":"official"},
              {"system":"https://example.org/native-healthkit-record","value":"producer-identifier"},
              {"type":{"coding":[{"system":"\(system)","code":"source-record"}]},"_use":{"id":"only"},"period":{"id":"only"}},
              {"type":{"coding":[{"system":"\(system)","code":"source-record"}]},"use":"official"},
              {"type":{"coding":[{"system":"\(system)","code":"unmatched-role"}]},"use":"official"}]}
            """
        let result = try evaluate(json, profile: heartRate)
        let uses = result.invariantFindings.filter { $0.rule.id == use }
        #expect(uses.map(\.occurrenceIndices) == [[2, 0], [3, 0]])
        #expect(uses.map(\.passed) == [false, true])
        #expect(result.invariantFindings.filter { $0.rule.id == root }.map(\.occurrenceIndices) == [[2], [3]])
        #expect(result.invariantFindings.first { $0.rule.id == period }?.passed == false)

        let missingUse = try evaluate(
            """
            {"resourceType":"Observation","identifier":[{"type":{"coding":[{"system":"\(system)","code":"source-record"}]}}]}
            """,
            profile: heartRate
        )
        #expect(missingUse.notApplicableRuleIDs.contains(use))
        #expect(!missingUse.invariantFindings.contains { $0.rule.id == use })

        let ambiguousIdentifiers = [
            """
            {"type":{"coding":[{"system":"\(system)","code":"source-record"},{"system":"\(system)","code":"source-output"}]}}
            """,
            """
            {"type":{"coding":[{"system":"\(system)","code":"source-record","_code":{"id":"metadata"}}]}}
            """,
            #"{"value":"no-type"}"#,
            """
            {"type":{"coding":[{"system":"\(system)","code":"Source-output"}]}}
            """,
            """
            {"type":{"coding":[{"system":"\(system)","code":"source-output"}]},"_modifierExtension":{}}
            """,
            """
            {"type":{"coding":[{"system":"\(system)","code":"source-output"}]},"implicitRules":"https://example.org/rules"}
            """,
            """
            {"type":{"coding":[{"system":"\(system)","code":"source-record"}]},"_system":{"id":"metadata"}}
            """,
            """
            {"type":{"coding":[{"system":"\(system)","code":"source-record"}]},"use":"official","period":{"start":[]}}
            """,
            """
            {"type":{"coding":[{"system":"\(system)","code":"source-output"}]},"use":"official","assigner":{"identifier":[]}}
            """,
            """
            {"type":{"coding":[{"system":"\(system)","code":"source-record"}]},"use":"official","_use":{"extension":[{}]}}
            """
        ]
        for ambiguous in ambiguousIdentifiers {
            let deferred = try evaluate(
                """
                {"resourceType":"Observation","identifier":[
                  {"type":{"coding":[{"system":"\(system)","code":"source-record"}]},"use":"official"},\(ambiguous)]}
                """,
                profile: heartRate
            )
            #expect(deferred.unresolvedRuleIDs.contains(use))
            #expect(deferred.unresolvedRuleIDs.contains(root))
            #expect(!deferred.invariantFindings.contains { $0.rule.id == use })
            #expect(!deferred.invariantFindings.contains { $0.rule.id == root })
        }
    }
}
