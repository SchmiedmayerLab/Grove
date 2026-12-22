//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Testing

@testable import GroveFHIRContract


struct AdapterResourceBoundaryTests {
    enum Adapter: String, CaseIterable {
        case dose = "MedicationAdministration"
        case statement = "MedicationStatement"
        case specimen = "Specimen"
        case prescription = "VisionPrescription"

        // Status, source-record.use and source-output.use in the pinned effective snapshot.
        var rules: (status: Int, slices: [Int]) {
            switch self {
            case .dose: (14076, [13921, 13975])
            case .statement: (15427, [15218, 15272])
            case .specimen: (2213, [2117, 2171])
            case .prescription: (15779, [15634, 15688])
            }
        }

        func root() throws -> [String: LosslessJSONValue] {
            let profile = try #require(ProfileClaims.adapterOnlyOutputProfiles[rawValue])
            let canonical = try #require(ExchangeGraph.canonicalStrings([profile]).first)
            return [
                "resourceType": .string(rawValue), "meta": .object(["profile": .array([.string(canonical)])]), "status": .string("outside-status")
            ]
        }

        func hasStatusFailure(_ result: ProfileValidationResult) -> Bool {
            result.diagnostics.contains {
                $0.code == "profile.generated-binding" && $0.location == rawValue + ".status" && $0.reason.contains("rule \(rules.status) failed")
            }
        }
    }

    @Test(arguments: Adapter.allCases)
    func unprovedRootOrMetaModifierDefersBeforeStatusEvaluation(_ adapter: Adapter) throws {
        let root = try adapter.root()
        let plain = try AdapterResourceInspection.inspect(.object(root))
        try #require(adapter.hasStatusFailure(plain))
        let modifiers: [String: LosslessJSONValue] = [
            "implicitRules": .string("urn:example:rules"),
            "_implicitRules": .object(["id": .string("unproved")]),
            "modifierExtension": .array([.object(["url": .string("urn:example:modifier"), "valueBoolean": .boolean(true)])]),
            "_modifierExtension": .array([.object(["id": .string("unproved")])])
        ]
        for (key, value) in modifiers {
            for onMeta in [false, true] {
                var changed = root
                if onMeta {
                    var meta = try #require(root["meta"]?.object)
                    meta[key] = value
                    changed["meta"] = .object(meta)
                } else {
                    changed[key] = value
                }
                let result = try AdapterResourceInspection.inspect(.object(changed))
                #expect(result.outcome == .indeterminate && result.diagnostics.map(\.code) == ["profile.unsupported-claim"])
            }
        }
    }

    @Test(arguments: Adapter.allCases)
    func ambiguousRoleDefersBothSliceBindingsAndKeepsStatusFailure(_ adapter: Adapter) throws {
        var root = try adapter.root()
        let canonical = try #require(BundleWrittenEntryChecks.claims(in: root).first)
        let package = adapter == .specimen ? "health-connect" : "healthkit"
        let identity = ["org.grovealliance.fhir." + package + "#0.10.0", canonical, "0.10.0"]
        let roles = ["source-record", "source-output"].map { role in
            LosslessJSONValue.object(["system": .string("https://grovealliance.org/fhir/mobile/CodeSystem/grove-identifier-role"), "code": .string(role)])
        }
        let ids = adapter.rules.slices
        for (index, codings) in [[roles[0]], [roles[1]], roles].enumerated() {
            root["identifier"] = .array([.object(["type": .object(["coding": .array(codings)]), "use": .string("outside-use")])])
            let written = LosslessJSONValue.object(root)
            let result = try AdapterResourceInspection.inspect(written)
            let evidence = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: identity))
            #expect(adapter.hasStatusFailure(result))
            let use = result.diagnostics.filter { $0.code == "profile.generated-binding" && $0.location == adapter.rawValue + ".identifier[0].use" }
            if index < ids.count {
                #expect(use.count == 1 && use.first?.reason.contains("rule \(ids[index]) failed") == true)
            } else {
                #expect(use.isEmpty)
                #expect(Set(ids).isSubset(of: Set(evidence.unresolvedRuleIDs)))
                #expect(evidence.findings.allSatisfy { !ids.contains($0.ruleID) })
                #expect(evidence.notApplicableRuleIDs.allSatisfy { !ids.contains($0) })
            }
        }
    }

    @Test(arguments: Adapter.allCases)
    func preCancelledInspectionThrowsOnSelectedAndDeferredInputs(_ adapter: Adapter) async throws {
        let root = try adapter.root()
        for written in [LosslessJSONValue.object(root), .object(root.filter { $0.key != "meta" })] {
            let child = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try AdapterResourceInspection.inspect(written)
            }
            await #expect(throws: CancellationError.self) { try await child.value }
        }
    }

    @Test(arguments: Adapter.allCases)
    func cancelledStatusCollectorRestoresPriorFindings(_ adapter: Adapter) async throws {
        let root = try adapter.root()
        let field = try #require(GeneratedProfileValidation.requiredBindingFields.firstIndex { $0.ruleID == adapter.rules.status })
        let prior = AdmissionFailure(ruleID: -1, location: "prior", kind: .binding)
        let expected = AdmissionFailure(ruleID: adapter.rules.status, location: adapter.rawValue + ".status", kind: .binding)
        var baseline = [prior]
        var budget = 4096
        try RequiredBindingEvaluator.collectFailuresThrowing(root, fields: [field], skipping: [], remaining: &budget, into: &baseline)
        try #require(baseline == [prior, expected])
        let child = Task {
            var findings = [prior]
            var remaining = 4096
            var checks = 0
            do {
                try RequiredBindingEvaluator.collectFailuresThrowing(
                    root, fields: [field], skipping: [], remaining: &remaining, into: &findings, checkCancellation: {
                        checks += 1
                        // Entry and the single field have passed. Cancel at the final checkpoint.
                        if checks == 3 { withUnsafeCurrentTask { $0?.cancel() } }
                        try Task.checkCancellation()
                    }
                )
                Issue.record("Cancelled collector returned")
            } catch is CancellationError {
                #expect(checks == 3 && findings == [prior])
                throw CancellationError()
            }
        }
        await #expect(throws: CancellationError.self) { try await child.value }
    }
}
