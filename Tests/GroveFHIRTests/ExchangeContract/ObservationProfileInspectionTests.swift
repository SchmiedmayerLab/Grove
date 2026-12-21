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

struct ObservationProfileInspectionTests {
    @Test
    func tableMatchesExistingClaimCatalog() throws {
        let rows = GeneratedProfileValidation.observationAdmissionSelections
        let selected = rows.filter(\.selectable)
        #expect(rows.count == 250)
        #expect(selected.count == 248)
        let names = Set(rows.map { $0.identity[1] })
        #expect(Set(selected.map { $0.identity[1] }) == names.intersection(ObservationProfileInspection.catalogCanonicals))
        #expect(rows.filter { !$0.selectable }.map { $0.identity[1].split(separator: "/").last } == [
            "grove-mobile-observation", "providers-observation"
        ])
        #expect(GeneratedProfileValidation.observationAdmissionApplications.count == 255)
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func audiogramRootProjectionPreservesLiteralResultAndExactFrequency() throws {
        func root(_ result: String) throws -> [String: LosslessJSONValue] {
            let json = """
            {"component":[{"code":{"text":"custom"},"extension":[{"url":"https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test",
            "extension":[{"url":"frequency","valueQuantity":{"value":250.0004}},{"url":"ear","valueCode":"left"}]}]\(result)}]}
            """
            return try #require(try LosslessJSONValue(parsing: Data(json.utf8)).object)
        }
        var remaining = 10
        let quantity = try root(#","valueQuantity":{"system":"http://unitsofmeasure.org","code":"dB","value":25}"#)
        let projected = try #require(try AudiogramPanelInvariant.project(quantity, remaining: &remaining))
        let component = try #require(projected.children(named: "component").first)
        let result = try #require(component.children(named: "value").first)
        #expect(result.stringMember("system") == "http://unitsofmeasure.org")
        #expect(result.stringMember("code") == "dB")
        #expect(result.children(named: "value") == [.number(25)])
        let children = try #require(component.children(named: "extension").first).children(named: "extension")
        let frequency = try #require(children.first).children(named: "value")
        let exact = try #require(Decimal(string: "250.0004"))
        #expect(frequency.first?.children(named: "value") == [.number(exact)])
        #expect(remaining == 9)

        let text = try root(#","valueString":"not a quantity""#)
        let textNode = try #require(try AudiogramPanelInvariant.project(text, remaining: &remaining))
        #expect(textNode.children(named: "component").first?.children(named: "value").isEmpty == true)
        let otherUnit = try root(#","valueQuantity":{"system":"http://unitsofmeasure.org","code":"Hz","value":25}"#)
        let unit = try #require(try AudiogramPanelInvariant.project(otherUnit, remaining: &remaining))
        #expect(unit.children(named: "component").first?.children(named: "value").first?.stringMember("code") == "Hz")
        let missingValue = try root(#","valueQuantity":{"system":"http://unitsofmeasure.org","code":"dB"}"#)
        let missing = try #require(try AudiogramPanelInvariant.project(missingValue, remaining: &remaining))
        #expect(missing.children(named: "component").first?.children(named: "value").first?.children(named: "value").isEmpty == true)
        let boolean = try #require(try AudiogramPanelInvariant.project(root(#","valueBoolean":true"#), remaining: &remaining))
        #expect(boolean.children(named: "component").first?.children(named: "value").isEmpty == true)
        let absent = try #require(try AudiogramPanelInvariant.project(root(""), remaining: &remaining))
        #expect(absent.children(named: "component").first?.children(named: "value").isEmpty == true)
        let ambiguous = try root(#","valueString":"x","valueQuantity":{"value":25}"#)
        #expect(try AudiogramPanelInvariant.project(ambiguous, remaining: &remaining) == nil)
    }

    // Run only with the exact released/pending guide corpus and regenerated profile plan.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_AUDIOGRAM_CORPUS_DIR"] != nil))
    func releasedAudiogramOfficialCorpus() throws {
        let location = try #require(ProcessInfo.processInfo.environment["GROVE_AUDIOGRAM_CORPUS_DIR"])
        let directory = URL(fileURLWithPath: location)
        func inspect(_ name: String, sha: String) throws -> ObservationProfileInspection.Evidence {
            let bytes = try Data(contentsOf: directory.appendingPathComponent(name))
            #expect(SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == sha)
            return try ObservationProfileInspection.inspect(bytes)
        }
        let control = try inspect("control.json", sha: "3173926d23613b37995b4d5aa7535fad3c9203f77259eefa951d6297075a5bee")
        #expect(control.result.outcome == .indeterminate)
        #expect(control.direct.count == 1 && control.direct.first?[1].hasSuffix("/healthkit-audiogram-panel") == true)
        #expect(!control.result.diagnostics.contains { $0.code == "healthkit-audiogram-panel-1" })
        let negatives = [
            ("catalog-frequency-without-code.json", "cada41d4d96ea072a10890911b73678ae728d9e7bfc273af9cc5bfd59506e37d"),
            ("coded-wrong-ear.json", "e92106bf2d339e7f5f82192f53213a2223dd8035af0fb3bc41cebfce4a7bb3f2"),
            ("coded-wrong-frequency.json", "6cf3e696aa7a79bc9b96fbe58dfc2d8daafbf0bf555f0c4da5627d4c9019ead8"),
            ("decimal-catalog-frequency-without-code.json", "0210ecb25d6b2181f94630bbd880abf43e256341cca04ab20a1bc32cefc48ba0"),
            ("duplicate-ear-frequency.json", "8e684ba31d779d41e18aaae3b39bc7c9f4219dc841eafa3ab9abb8abf416dd50"),
            ("other-coding-at-catalog-frequency.json", "0e5e6a4bd51c2c1fc8fca15a8ffeb2f4615f095ac7de27fdd3429f157846c87b"),
            ("uncoded-other-unit.json", "1cef99a925f50533a02aa7e335039cc0855600d4667eee70b7ce20ddc2283847"),
            ("uncoded-text-value.json", "cf5f81bf1e8fe77b19780423a148c93897de178a8d164049f2a7d21fe62d0b2c"),
            ("uncoded-without-value.json", "ceeb37737a6e9d893ca78728aef8c7a687f3f208f1e4d291df34b3450885cf59")
        ]
        for (name, digest) in negatives {
            let evidence = try inspect(name, sha: digest)
            #expect(evidence.direct == control.direct)
            #expect(evidence.result.outcome == .invalid)
            let matches = evidence.result.diagnostics.filter { $0.code == "healthkit-audiogram-panel-1" }
            #expect(matches.count == 1 && matches.first?.location == "Observation", "\(name)")
        }

        // The official validator must reject the missing required slice at Observation.component.extension.
        let bytes = try Data(contentsOf: directory.appendingPathComponent("missing-sensitivity-test.json"))
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try #require(digest == "19616f68d68971923b33c70ca5ca7bef39cfd75f6b9e40df013200d5b1538017")
        let root = try #require(LosslessJSONValue(parsing: bytes).object)
        var remaining = 4096
        #expect(try AudiogramPanelInvariant.project(root, remaining: &remaining) == nil)
        let missing = try ObservationProfileInspection.inspect(bytes)
        #expect(missing.direct == control.direct)
        #expect(missing.result.outcome != .valid)
        #expect(!missing.result.diagnostics.contains { $0.code == "healthkit-audiogram-panel-1" })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_OBSERVATION_PROFILE_CORPUS_DIR"] != nil))
    func inheritedRootStaticRulesAreEvaluatedOnceAcrossSelectedModes() throws {
        let bytes = try fixture(
            "blood-pressure.json", sha: "fd14283a1e7c22d3b001db1e4ea761a939da62f5b2a672c2a8380b86995b48ea"
        )
        let control = try ObservationProfileInspection.inspect(bytes)
        try #require(control.direct.count == 2)
        let plan = try commonPlan(control)
        #expect(Set(plan.staticRuleIDs) == [632, 633, 634])
        #expect(plan.staticRuleIDs.count == 3)
        var observation = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        observation["bodySite"] = ["coding": [["system": "http://example.org/foreign", "code": "arm"]]]
        observation["method"] = ["coding": [["system": "http://example.org/foreign", "code": "method"]]]
        let invalid = try ObservationProfileInspection.inspect(JSONSerialization.data(withJSONObject: observation))
        #expect(invalid.direct == control.direct)
        #expect(invalid.result.outcome == .invalid)
        #expect(invalid.result.diagnostics.filter { $0.code == "grove-mobile-body-site-1" }.count == 1)
        #expect(invalid.result.diagnostics.filter { $0.code == "grove-mobile-method-1" }.count == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_OBSERVATION_PROFILE_CORPUS_DIR"] != nil))
    func exactGuideObservationsAndRefusals() throws {
        let positive = try fixture(
            "audiogram.json", sha: "a685e464eee473fa0d67ea35722d655fedcc0a09d322631d1c276024173cfb55"
        )
        let negative = try fixture(
            "audiogram-duplicate.json", sha: "8e684ba31d779d41e18aaae3b39bc7c9f4219dc841eafa3ab9abb8abf416dd50"
        )
        let unpaired = try fixture(
            "ecg-unpaired.json", sha: "b99ca0a1bea51d3bc6bbb2ea73f4ac5579ad1b5007c3277598b527c44d514016"
        )
        let pair = try fixture(
            "blood-pressure.json", sha: "fd14283a1e7c22d3b001db1e4ea761a939da62f5b2a672c2a8380b86995b48ea"
        )
        let sensor = try fixture(
            "sensor-ecg.json", sha: "6821cfe19b4e68567844b5935058d5fd6b14c84f1d19f2ff3a1f4130d1cfdd36"
        )
        let control = try ObservationProfileInspection.inspect(positive)
        #expect(control.direct.count == 1 && control.direct.first?[1].hasSuffix("/healthkit-audiogram-panel") == true)
        #expect(control.result.outcome == .indeterminate)
        let duplicate = try ObservationProfileInspection.inspect(negative)
        #expect(duplicate.direct == control.direct)
        #expect(duplicate.result.outcome == .invalid)
        let panel = duplicate.result.diagnostics.filter { $0.code == "healthkit-audiogram-panel-1" }
        #expect(panel.count == 1 && panel.first?.location == "Observation" && panel.first?.reason.contains("rule 3350 failed") == true)
        #expect(!control.result.diagnostics.contains { $0.code == "healthkit-audiogram-panel-1" })
        let notPaired = try ObservationProfileInspection.inspect(unpaired)
        #expect(notPaired.direct.isEmpty && notPaired.result.outcome == .indeterminate)
        let bloodPressure = try ObservationProfileInspection.inspect(pair)
        #expect(bloodPressure.direct.count == 2)
        #expect(bloodPressure.imposed.map { $0[1] } == ["http://hl7.org/fhir/StructureDefinition/bp"])
        #expect(bloodPressure.result.outcome == .indeterminate)
        let ecg = try ObservationProfileInspection.inspect(sensor)
        #expect(ecg.direct.count == 2 && ecg.result.outcome == .indeterminate)
        try writtenMutations(pair)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_OBSERVATION_PROFILE_CORPUS_DIR"] != nil))
    func exactGuideInvariantRejection() throws {
        let bytes = try fixture(
            "heart-rate-foreign-code.json", sha: "59da0b25bece4ce0b2ec55ae85300ce4a1e5284843a4dbd8620b952b63255593"
        )
        let result = try ObservationProfileInspection.inspect(bytes)
        #expect(result.direct.count == 1)
        #expect(result.result.outcome == .invalid)
        #expect(result.result.diagnostics.contains { $0.code == "grove-mobile-code-system-1" })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_OBSERVATION_PROFILE_CORPUS_DIR"] != nil))
    func combinedPlanPreservesFailuresAtBothComponentPaths() throws {
        let bytes = try fixture(
            "blood-pressure.json", sha: "fd14283a1e7c22d3b001db1e4ea761a939da62f5b2a672c2a8380b86995b48ea"
        )
        var control = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let meta = try #require(control["meta"] as? [String: Any])
        let claims = try #require(meta["profile"] as? [String])
        let original = try ObservationProfileInspection.inspect(bytes)
        try #require(original.direct.count == 2 && original.imposed.count == 1)
        try compareSharedPlans(bytes, evidence: original)
        var components = try #require(control["component"] as? [[String: Any]])
        try #require(components.count == 2)
        for index in components.indices {
            components[index].removeValue(forKey: "valueQuantity")
            components[index]["dataAbsentReason"] = [
                "coding": [["system": "https://example.org/foreign", "code": "foreign"]]
            ]
        }
        control["component"] = components
        let negative = try JSONSerialization.data(withJSONObject: control)
        let inspected = try ObservationProfileInspection.inspect(negative)
        #expect(inspected.direct == original.direct && inspected.imposed == original.imposed)
        #expect(inspected.result.outcome == .invalid)
        let failures = try compareSharedPlans(negative, evidence: inspected)
        let first = failures.filter { $0.kind == .binding && $0.location == "Observation.component[0].dataAbsentReason" }
        let second = failures.filter { $0.kind == .binding && $0.location == "Observation.component[1].dataAbsentReason" }
        #expect(!Set(first.map(\.ruleID)).isDisjoint(with: second.map(\.ruleID)))
        // Repeated requests and reversed written claim order use the same ordered common plan.
        #expect(try ObservationProfileInspection.inspect(negative).result == inspected.result)
        control["meta"] = ["profile": Array(claims.reversed())]
        let reverse = try ObservationProfileInspection.inspect(JSONSerialization.data(withJSONObject: control))
        #expect(reverse.direct == Array(inspected.direct.reversed()))
        #expect(reverse.imposed == inspected.imposed && reverse.inherited == inspected.inherited)
        #expect(reverse.result == inspected.result)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_OBSERVATION_PROFILE_CORPUS_DIR"] != nil))
    func claimOrderIndependentUnderOccurrencePressure() throws {
        let bytes = try fixture(
            "blood-pressure.json", sha: "fd14283a1e7c22d3b001db1e4ea761a939da62f5b2a672c2a8380b86995b48ea"
        )
        var value = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let meta = try #require(value["meta"] as? [String: Any])
        let claims = try #require(meta["profile"] as? [String])
        let components = try #require(value["component"] as? [[String: Any]])
        // 200 genuine BP component occurrences fit the independent modifier-context node bound.
        value["component"] = (0..<100).flatMap { _ in components }
        let pressured = try JSONSerialization.data(withJSONObject: value)
        let first = try ObservationProfileInspection.inspect(pressured)
        try #require(first.direct.count == 2 && first.imposed.count == 1)
        let root = try #require(LosslessJSONValue(parsing: pressured).object)
        let combined = try commonPlan(first)
        var remaining = 4096
        let summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(
            root, plan: combined, skipping: [], remaining: &remaining
        )
        #expect(remaining < 512)
        var seen: Set<ProducerDiagnostic> = []
        #expect(Array(first.result.diagnostics.dropLast()) == summary.diagnostics(after: []).filter { seen.insert($0).inserted })
        value["meta"] = ["profile": Array(claims.reversed())]
        let second = try ObservationProfileInspection.inspect(JSONSerialization.data(withJSONObject: value))
        #expect(second.direct == Array(first.direct.reversed()))
        #expect(second.imposed == first.imposed && second.inherited == first.inherited)
        #expect(second.result == first.result)
        #expect(first.result.outcome != .valid)
    }

    @Test
    func cancelledInspectionThrows() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try ObservationProfileInspection.inspect(Data())
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @discardableResult
    private func compareSharedPlans(
        _ bytes: Data, evidence: ObservationProfileInspection.Evidence
    ) throws -> [AdmissionFailure] {
        let root = try #require(LosslessJSONValue(parsing: bytes).object)
        let applications = try selectedApplications(evidence)
        let coverage = GeneratedProfileValidation.observationAdmissionCoverageSHA256
        var separate: [AdmissionFailure] = []
        var separatePlans: [ProfileAdmissionEvaluator.Plan] = []
        var separateRemaining = 4096
        for application in applications {
            let plan = try #require(ProfileAdmissionEvaluator.makePlan(
                applications: [application], resourceType: "Observation", inventoryCoverage: coverage
            ))
            separatePlans.append(plan)
            separate += try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(
                root, plan: plan, skipping: [], remaining: &separateRemaining
            ).failures
        }
        let combined = try #require(ProfileAdmissionEvaluator.makePlan(
            applications: applications, resourceType: "Observation", inventoryCoverage: coverage
        ))
        #expect(combined.direct.count < separatePlans.reduce(0) { $0 + $1.direct.count })
        #expect(combined.inherited.count < separatePlans.reduce(0) { $0 + $1.inherited.count })
        #expect(combined.bindings.count < separatePlans.reduce(0) { $0 + $1.bindings.count })
        #expect(nestedCount(combined) < separatePlans.reduce(0) { $0 + nestedCount($1) })
        var combinedRemaining = 4096
        let summary = try ProfileAdmissionEvaluator.evaluateCheckedRootThrowing(
            root, plan: combined, skipping: [], remaining: &combinedRemaining
        )
        #expect(separateRemaining > 0)
        #expect(combinedRemaining >= separateRemaining)
        #expect(Set(summary.failures) == Set(separate))
        var seen: Set<ProducerDiagnostic> = []
        let diagnostics = summary.diagnostics(after: []).filter { seen.insert($0).inserted }
        #expect(Array(evidence.result.diagnostics.dropLast()) == diagnostics)
        return summary.failures
    }

    private func nestedCount(_ plan: ProfileAdmissionEvaluator.Plan) -> Int {
        plan.nested.ordinary.count + plan.nested.identifierGroups.reduce(0) { $0 + $1.fields.count }
    }

    private func selectedApplications(_ evidence: ObservationProfileInspection.Evidence) throws -> [ProfileAdmissionEvaluator.Application] {
        let available = GeneratedProfileValidation.observationAdmissionApplications
        let ordered = evidence.direct.sorted { $0.lexicographicallyPrecedes($1) } + evidence.imposed
        return try ordered.map { identity in
            try #require(available.first { $0.identity == identity })
        }
    }

    private func commonPlan(_ evidence: ObservationProfileInspection.Evidence) throws -> ProfileAdmissionEvaluator.Plan {
        try #require(ProfileAdmissionEvaluator.makePlan(
            applications: selectedApplications(evidence),
            resourceType: "Observation",
            inventoryCoverage: GeneratedProfileValidation.observationAdmissionCoverageSHA256
        ))
    }

    private func writtenMutations(_ bytes: Data) throws {
        var root = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let meta = try #require(root["meta"] as? [String: Any])
        let claims = try #require(meta["profile"] as? [String])
        let unsupportedClaims = [
            claims + [claims[0]],
            claims.map { $0 + "|0.10.0" },
            ["https://example.org/StructureDefinition/unknown"],
            claims + ["http://hl7.org/fhir/StructureDefinition/bp"],
            claims + ["https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-heart-rate"],
            ["https://grovealliance.org/fhir/mobile/StructureDefinition/grove-mobile-observation"],
            ["http://hl7.org/fhir/StructureDefinition/bmi"]
        ]
        for changedClaims in unsupportedClaims {
            root["meta"] = ["profile": changedClaims]
            let result = try ObservationProfileInspection.inspect(JSONSerialization.data(withJSONObject: root))
            #expect(result.direct.isEmpty && result.result.outcome == .indeterminate)
        }
        root["meta"] = ["profile": claims, "_profile": [["extension": [["url": "https://example.org/metadata"]]]]]
        let metadata = try ObservationProfileInspection.inspect(JSONSerialization.data(withJSONObject: root))
        #expect(metadata.direct.isEmpty && metadata.result.outcome == .indeterminate)
        root["meta"] = meta
        root["modifierExtension"] = [["url": "https://example.org/modifier", "valueBoolean": true]]
        let modifier = try ObservationProfileInspection.inspect(JSONSerialization.data(withJSONObject: root))
        #expect(modifier.direct.isEmpty && modifier.result.outcome == .indeterminate)
        root.removeValue(forKey: "modifierExtension")
        var components = try #require(root["component"] as? [[String: Any]])
        try #require(!components.isEmpty)
        components[0]["modifierExtension"] = [["url": "https://example.org/modifier", "valueBoolean": true]]
        root["component"] = components
        let nested = try ObservationProfileInspection.inspect(JSONSerialization.data(withJSONObject: root))
        #expect(nested.direct.isEmpty && nested.result.outcome == .indeterminate)
    }

    private func fixture(_ name: String, sha: String) throws -> Data {
        let directory = try #require(ProcessInfo.processInfo.environment["GROVE_OBSERVATION_PROFILE_CORPUS_DIR"])
        let bytes = try Data(contentsOf: URL(fileURLWithPath: directory).appendingPathComponent(name))
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try #require(digest == sha)
        return bytes
    }
}
