//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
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


struct StudyCorpusAdmissionTests {
    private struct Manifest: Decodable {
        struct Case: Decodable {
            let id: String
            let inputSHA256: String
            let inputBytes: Int
            let resourceType: String
            let snapshotIdentity: [String]
            let expectedScoped: String
            let requiredLocation: String?
            let requiredKind: String?
        }

        struct Graph: Decodable {
            let file: String
            let inputSHA256: String
            let inputBytes: Int
            let purpose: String?
            let unprofiledPlanIndex: Int?
        }

        let nativeAdmissionQualified: Bool
        let cases: [Case]
        let graphs: [Graph]
        let mobileContext: Graph
        let trovePublication: Graph
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func input(_ directory: URL, _ graph: Manifest.Graph) throws -> Data {
        let data = try Data(contentsOf: directory.appendingPathComponent(graph.file))
        try #require(data.count == graph.inputBytes && digest(data) == graph.inputSHA256)
        return data
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_STUDY_CORPUS_DIR"] != nil))
    func originalResourceAndPurposeSpecificGraphControls() throws {
        let (directory, manifest) = try loadCorpus()
        try verifyResources(manifest.cases, directory: directory)
        for graph in manifest.graphs {
            let purpose: StudyCollectionInspection.Purpose = graph.purpose == "definitions" ? .definitions : .delivery
            let result = try StudyCollectionInspection.inspect(json: input(directory, graph), purpose: purpose)
            // The corrected guide's separate graph companion decides the target and canonical negatives.
            #expect(result.outcome == .indeterminate)
            #expect(result.diagnostics.contains { $0.location == "Bundle" && $0.code == "profile.graph-coverage" })
            if graph.file == "study-graph-completed.json" {
                try wrongProfileRemainsUnsupported(input(directory, graph))
            }
        }
        let publication = try StudyCollectionInspection.inspect(json: input(directory, manifest.trovePublication), purpose: .definitions)
        #expect(publication.outcome == .indeterminate)
        let context = try input(directory, manifest.mobileContext)
        let ordinary = WearableProfileValidator.validate(graphJSON: context, kind: .active)
        let scoped = try ExchangeGraph.inspectReceivedStudyContextProfiles(json: context, kind: .active)
        // An identity-only StudyContext protocol stub has no full Study profile claim.
        #expect(scoped == ordinary)
        let definitions = try #require(manifest.graphs.first { $0.purpose == "definitions" })
        try verifyClaimedContext(context, definitions: input(directory, definitions), planIndex: try #require(manifest.mobileContext.unprofiledPlanIndex))
        #expect(!WearableProfileValidator.admissionQualified)
    }

    private func verifyResources(_ cases: [Manifest.Case], directory: URL) throws {
        var eligible = 0
        var identities: Set<ProfileSnapshotIdentity> = []
        for row in cases {
            let data = try input(directory, row)
            let written = try LosslessJSONValue(parsing: data)
            let inspection = try StudyProfileInspection.inspect(written, expectedType: row.resourceType)
            if row.expectedScoped == "unsupported" {
                #expect(inspection.selectedIdentity == nil)
                #expect(!inspection.selected && inspection.result.outcome == .indeterminate)
                continue
            }
            eligible += 1
            let actual = try #require(inspection.selectedIdentity)
            #expect(inspection.selected)
            #expect(actual.inventoryKey == row.snapshotIdentity)
            identities.insert(actual)
            if let location = row.requiredLocation, let kind = row.requiredKind {
                let rule = try requiredFailureRule(identity: actual.inventoryKey, location: location, kind: kind)
                #expect(inspection.result.outcome == .invalid)
                #expect(inspection.result.diagnostics.contains {
                    $0.code == "profile.generated-" + kind && $0.location == location && $0.reason.contains("rule \(rule) failed")
                })
            } else {
                // Without a separately reviewed rejection, an official negative with an
                // unmapped invariant must stay indeterminate in this scope.
                #expect(row.expectedScoped == "indeterminate" || row.expectedScoped == "deferred-negative")
                #expect(inspection.result.outcome == .indeterminate)
            }
        }
        #expect(eligible == 29)
        #expect(identities.count == 5)
    }

    /// Resolve only the explicitly reviewed resource-negative controls against the final generated inventory.
    private func requiredFailureRule(identity: [String], location: String, kind: String) throws -> Int {
        if kind == "binding" {
            try #require(location == "Task.status")
            let index = try #require(GeneratedProfileValidation.requiredBindingProfiles[identity])
            let fields = GeneratedProfileValidation.requiredBindingProfileShapes[index].fields.map { GeneratedProfileValidation.requiredBindingFields[$0] }
            return try #require(fields.first { $0.name == "status" }).ruleID
        }
        try #require(kind == "structural")
        let fields: [StructuralRuleEvaluator.Field]
        if location == "Task.identifier[0].system" {
            let profile = try #require(GeneratedProfileValidation.nestedStructuralProfiles[identity])
            fields = profile.fields.map { GeneratedProfileValidation.nestedStructuralFields[$0] }.filter {
                $0.identifierSliceBindingField == nil && $0.parents.map(\.name) == ["identifier"] && $0.name == "system"
            }
        } else {
            try #require(["ActivityDefinition.code", "ActivityDefinition.intent", "PlanDefinition.action", "Task.for"].contains(location))
            let profile = try #require(GeneratedProfileValidation.structuralProfiles[identity])
            fields = profile.fields.map { GeneratedProfileValidation.structuralFields[$0] }.filter {
                profile.resourceType + "." + $0.name == location
            }
        }
        try #require(fields.count == 1)
        let field = try #require(fields.first)
        return try #require(field.checks.first { $0.predicate == .minimum(1) }).id
    }

    private func wrongProfileRemainsUnsupported(_ original: Data) throws {
        var root = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
        var entries = try #require(root["entry"] as? [[String: Any]])
        var task = try #require(entries[0]["resource"] as? [String: Any])
        task["meta"] = ["profile": ["https://grovealliance.org/fhir/study/StructureDefinition/grove-study-component"]]
        entries[0]["resource"] = task
        root["entry"] = entries
        let changed = try JSONSerialization.data(withJSONObject: root)
        let result = try StudyCollectionInspection.inspect(json: changed, purpose: .delivery)
        #expect(result.outcome == .indeterminate)
        #expect(result.diagnostics.contains { $0.location == "Bundle.entry[0].resource" && $0.code == "profile.unsupported-claim" })
    }
}

extension StudyCorpusAdmissionTests {
    private func loadCorpus() throws -> (URL, Manifest) {
        let directory = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["GROVE_STUDY_CORPUS_DIR"]))
        let bytes = try Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        try #require(digest(bytes) == "ab11b83698c257afe038ad72830e1969c391ce7bfe97a63fc0ec2d9662a032ab")
        let manifest = try JSONDecoder().decode(Manifest.self, from: bytes)
        try #require(manifest.cases.count == 52 && manifest.graphs.count == 5 && !manifest.nativeAdmissionQualified)
        return (directory, manifest)
    }

    private func input(_ directory: URL, _ row: Manifest.Case) throws -> Data {
        let data = try Data(contentsOf: directory.appendingPathComponent(row.id + ".json"))
        try #require(data.count == row.inputBytes && digest(data) == row.inputSHA256)
        return data
    }

    private func verifyClaimedContext(_ context: Data, definitions: Data, planIndex: Int) throws {
        let bundle = try #require(JSONSerialization.jsonObject(with: definitions) as? [String: Any])
        let resources = try #require(bundle["entry"] as? [[String: Any]])
            .compactMap { $0["resource"] as? [String: Any] }
        let protocolResource = try #require(resources.first { $0["resourceType"] as? String == "PlanDefinition" })
        let actions = try #require(protocolResource["action"] as? [[String: Any]])
        let mode = try #require(GeneratedProfileValidation.studyAdmissionModes.first { $0.resourceType == "PlanDefinition" })
        let unsupported = try #require(GeneratedProfileValidation.studyAdmissionModes.first { $0.resourceType == "ActivityDefinition" })
        let profile = try #require(GeneratedProfileValidation.structuralProfiles[mode.direct.inventoryKey])
        let actionField = try #require(profile.fields.map { GeneratedProfileValidation.structuralFields[$0] }.first { $0.name == "action" })
        let minimum = try #require(actionField.checks.first { $0.predicate == .minimum(1) })
        let prefix = "Bundle.entry[\(planIndex)].resource"

        for (claim, includeActions) in [(mode.direct.canonical, true), (mode.direct.canonical, false), (unsupported.direct.canonical, true)] {
            var root = try #require(JSONSerialization.jsonObject(with: context) as? [String: Any])
            var entries = try #require(root["entry"] as? [[String: Any]])
            try #require(entries.indices.contains(planIndex))
            var plan = try #require(entries[planIndex]["resource"] as? [String: Any])
            try #require(plan["resourceType"] as? String == "PlanDefinition" && plan["meta"] == nil)
            plan["meta"] = ["profile": [claim]]
            plan["action"] = includeActions ? actions : nil
            entries[planIndex]["resource"] = plan
            root["entry"] = entries
            let graph = try JSONSerialization.data(withJSONObject: root)
            // These are received graph controls; the existing receiver checks the context key shape.
            _ = try ExchangeGraph(validating: graph, kind: .active)
            let result = try ExchangeGraph.inspectReceivedStudyContextProfiles(json: graph, kind: .active)
            let local = result.diagnostics.filter { $0.location == prefix || $0.location.hasPrefix(prefix + ".") }
            if claim == mode.direct.canonical {
                #expect(local.contains { $0.code == "profile.graph-coverage" && $0.location == prefix })
                #expect(local.contains { $0.code == "profile.study-cross-version-binding" && $0.location == prefix })
                let rejection = local.filter { $0.code.hasPrefix("profile.generated-") }
                if includeActions {
                    #expect(rejection.isEmpty)
                } else {
                    #expect(result.outcome == .invalid)
                    #expect(rejection.contains { $0.location == prefix + ".action" && $0.reason.contains("rule \(minimum.id) failed") })
                }
            } else {
                #expect(local.map(\.code) == ["profile.unsupported-claim"])
                #expect(local.map(\.location) == [prefix])
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GROVE_STUDY_CORPUS_DIR"] != nil))
    func crossVersionTermsCannotInheritCoreMembership() throws {
        let (directory, manifest) = try loadCorpus()
        let planRow = try #require(manifest.cases.first { $0.id == "study-PlanDefinition-GroveStudyProtocolExample" })
        let original = try input(directory, planRow)
        let core = ["hl7.fhir.r4.core#4.0.1", "http://hl7.org/fhir/StructureDefinition/PlanDefinition", "4.0.1"]
        for accepted in [true, false] {
            var plan = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
            var actions = try #require(plan["action"] as? [[String: Any]])
            try #require(!actions.isEmpty)
            func code(_ member: String) -> String { accepted ? member : "not-an-r4-member" }
            actions[0]["priority"] = code("routine")
            actions[0]["condition"] = [["kind": code("applicability")]]
            actions[0]["relatedAction"] = [["actionId": "target", "relationship": code("after")]]
            actions[0]["participant"] = [["type": code("patient")]]
            actions[0]["groupingBehavior"] = code("logical-group")
            actions[0]["selectionBehavior"] = code("all")
            actions[0]["requiredBehavior"] = code("must")
            actions[0]["precheckBehavior"] = code("yes")
            actions[0]["cardinalityBehavior"] = code("single")
            plan["action"] = actions
            let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: plan))
            let inspection = try StudyProfileInspection.inspect(written, expectedType: "PlanDefinition")
            let deferred = try verifyCrossVersionDeferral(written, inspection: inspection, expected: planRow.snapshotIdentity, count: 9)
            let coreEvidence = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: core))
            for ruleID in deferred {
                let finding = try #require(coreEvidence.findings.first { $0.ruleID == ruleID })
                #expect(!finding.occurrences.isEmpty)
                #expect(finding.occurrences.allSatisfy { $0.membership == (accepted ? .member : .nonmember) })
            }
        }

        let table = try r4IdentifierUseTable()
        for id in ["study-task-control", "study-questionnaire-task-control"] {
            let row = try #require(manifest.cases.first { $0.id == id })
            let original = try input(directory, row)
            for code in ["official", "Official"] {
                #expect(table.primitive(.string(code)) == (code == "official" ? .member : .nonmember))
                var task = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
                var identifiers = try #require(task["identifier"] as? [[String: Any]])
                try #require(!identifiers.isEmpty)
                identifiers[0]["use"] = code
                task["identifier"] = identifiers
                let written = try LosslessJSONValue(parsing: JSONSerialization.data(withJSONObject: task))
                let inspection = try StudyProfileInspection.inspect(written, expectedType: "Task")
                _ = try verifyCrossVersionDeferral(written, inspection: inspection, expected: row.snapshotIdentity, count: 1)
            }
        }
    }

    private func verifyCrossVersionDeferral(
        _ written: LosslessJSONValue, inspection: StudyResourceInspection, expected: [String], count: Int
    ) throws -> Set<Int> {
        let identity = try #require(inspection.selectedIdentity)
        #expect(identity.inventoryKey == expected)
        #expect(inspection.result.outcome == .indeterminate)
        let mode = try #require(GeneratedProfileValidation.studyAdmissionModes.first { $0.direct == identity })
        let deferred = Set(inspection.unresolvedCrossVersionBindingRuleIDs)
        #expect(deferred == Set(mode.unresolvedCrossVersionBindingRuleIDs))
        #expect(deferred.count == count)
        #expect(inspection.result.diagnostics.contains { $0.code == "profile.study-cross-version-binding" })
        let detailed = try #require(RequiredBindingEvaluator.evaluate(written, profileIdentity: identity.inventoryKey))
        #expect(detailed.identity == expected)
        #expect(deferred.isSubset(of: detailed.unresolvedRuleIDs))
        #expect(deferred.isDisjoint(with: detailed.findings.map(\.ruleID)))
        #expect(deferred.isDisjoint(with: detailed.notApplicableRuleIDs))
        return deferred
    }

    private func r4IdentifierUseTable() throws -> RequiredBindingEvaluator.Table {
        let candidates = try GeneratedProfileValidation.requiredBindingFields.filter { field in
            let rule = try LosslessJSONValue(parsing: Data(field.canonicalRule.utf8))
            return rule.object?["kind"]?.string == "binding"
                && rule.object?["value"]?.object?["valueSet"]?.string == "http://hl7.org/fhir/ValueSet/identifier-use|4.0.1"
        }
        let indexes = Set(candidates.map(\.table))
        try #require(indexes.count == 1)
        let index = try #require(indexes.first)
        let table = GeneratedProfileValidation.requiredBindingTables[index]
        #expect(table.coding(.object([
            "system": .string("http://hl7.org/fhir/identifier-use"), "version": .string("4.0.1"), "code": .string("official")
        ])) == .member)
        return table
    }
}
