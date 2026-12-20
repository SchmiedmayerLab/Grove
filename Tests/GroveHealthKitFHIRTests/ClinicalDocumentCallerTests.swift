//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if canImport(HealthKit)
import Foundation
@testable import GroveFHIRContract
import Testing


struct ClinicalDocumentCallerTests {
    enum RelationshipMutation: CaseIterable {
        case replaces
        case extraIdentifier
    }

    @Test
    func generatedClinicalInspectorUsesReceivedGraphPath() throws {
        let checks = try #require(ClinicalAdmission.inspection(
            modes: GeneratedProfileValidation.clinicalProfileSelections,
            applications: GeneratedProfileValidation.clinicalAdmissionApplications,
            registrations: GeneratedProfileValidation.clinicalAdmissionRegistrations,
            coverage: GeneratedProfileValidation.clinicalAdmissionCoverageSHA256
        ))
        let bytes = try golden()
        let baseline = try ExchangeGraph.inspectReceivedClinicalProfiles(json: bytes, kind: .active, clinical: checks)
        #expect(baseline.outcome == .indeterminate)
        let entries = try #require(LosslessJSONValue(parsing: bytes).object?["entry"]?.array)
        let primary = try #require(entries[0].object?["fullUrl"]?.string)
        let sibling = try #require(entries[2].object?["fullUrl"]?.string)
        var text = String(decoding: bytes, as: UTF8.self)
        let anchor = try #require(text.range(of: #""appends""#))
        let literal = try #require(text.range(of: primary, range: anchor.upperBound..<text.endIndex))
        text.replaceSubrange(literal, with: sibling)
        let rejected = try ExchangeGraph.inspectReceivedClinicalProfiles(json: Data(text.utf8), kind: .active, clinical: checks)
        #expect(rejected.outcome == .invalid)
        let links = rejected.diagnostics.filter { $0.code == ExchangeGraphRule.clinicalRecordAttachmentGraph.rawValue }
        #expect(links.map(\.location) == ["Bundle.entry[1].resource.relatesTo.target"])
        #expect(!WearableProfileValidator.admissionQualified)
    }

    @Test
    func clinicalCallerPassesOriginalEntryToEachSelectedSnapshotOnlyOnce() throws {
        let bytes = try golden()
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let entries = try #require(LosslessJSONValue(parsing: bytes).object?["entry"]?.array)
        let primary = try #require(entries.first?.object?["resource"])
        let names = BundleWrittenEntryChecks.claims(in: try #require(primary.object))
        try #require(names.count == 2)
        let ids = [
            ProfileSnapshotIdentity(package: "org.grovealliance.fhir.clinical-records#0.10.0", canonical: names[0], version: "0.10.0"),
            ProfileSnapshotIdentity(package: "org.grovealliance.fhir.healthkit#0.10.0", canonical: names[1], version: "0.10.0")
        ]
        var observed: [ProfileSnapshotIdentity] = []
        var selections = 0
        let proofs = GraphTargetProfileProofs(
            graph: graph,
            rawEntries: entries,
            requiredCodeSets: [:],
            references: .init(entries: graph.bundle.entry ?? []),
            clinical: .init(select: { resource in
                selections += 1
                guard resource == primary else {
                    return nil
                }
                return DocumentProfileSelection(direct: ids, imposed: Array(ids.reversed()), unresolvedProfileReferenceIDs: [42])
            }, failures: { resource, identity in
                #expect(resource == primary)
                observed.append(identity)
                return []
            })
        )
        #expect(try proofs.inspectedResult(at: 0)?.outcome == .indeterminate)
        #expect(try proofs.inspectedResult(at: 0)?.outcome == .indeterminate)
        #expect(try proofs.inspectedResult(at: 1)?.outcome == .indeterminate)
        #expect(selections == 2)
        #expect(observed == ids)
    }

    @Test
    func partialCoverageRetainsKnownFailure() throws {
        let bundle = try LosslessJSONValue(parsing: golden())
        let input = try #require(bundle.object?["entry"]?.array?.first?.object?["resource"])
        let finding = ExchangeGraphRule.healthkitClinicalFhirRepresentation.diagnostic
        let claims = BundleWrittenEntryChecks.claims(in: try #require(input.object))
        let ids = claims.map { ProfileSnapshotIdentity(package: "fixture", canonical: $0, version: "fixture") }
        let checks = ClinicalInspection(
            select: { _ in DocumentProfileSelection(direct: ids, imposed: [], unresolvedProfileReferenceIDs: [42]) },
            failures: { _, _ in [finding] }
        )
        let result = try checks.inspect(input, claims: claims, link: .notRequired)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains(finding))
    }

    @Test
    func swappedAdapterClaimIsRejected() throws {
        try checkMutation(
            after: "grove-clinical-record-attachment",
            from: "healthkit-clinical-record-attachment",
            to: "healthkit-clinical-record-document",
            rule: .mobileOutputDocumentProfile
        )
    }

    @Test
    func unsupportedHealthKitPayloadReleaseIsRejected() throws {
        try checkMutation(after: "contentType", from: "fhirVersion=4.0", to: "fhirVersion=9.9", rule: .healthkitClinicalFhirRepresentation)
    }

    @Test
    func danglingAttachmentTargetIsRejected() throws {
        try checkMutation(
            after: #""appends""#,
            from: "urn:uuid:bd399762-7aea-5d24-a2d7-9b7b62dbc6e1",
            to: "urn:uuid:00000000-0000-4000-8000-000000000001",
            rule: .mobileExchangeResolvedReference
        )
    }

    @Test
    func resolvedSiblingIsNotTheClinicalPrimary() throws {
        let bytes = try golden()
        let entries = try #require(LosslessJSONValue(parsing: bytes).object?["entry"]?.array)
        let primary = try #require(entries[0].object?["fullUrl"]?.string)
        let sibling = try #require(entries[2].object?["fullUrl"]?.string)
        var text = String(decoding: bytes, as: UTF8.self)
        let anchor = try #require(text.range(of: #""appends""#))
        let literal = try #require(text.range(of: primary, range: anchor.upperBound..<text.endIndex))
        text.replaceSubrange(literal, with: sibling)
        let checks = ClinicalInspection(select: { _ in nil }, failures: { _, _ in [] })
        let proofs = try makeProofs(Data(text.utf8), checks)
        let result = try #require(try proofs.inspectedResult(at: 1))
        #expect(result.outcome == .invalid)
        let links = result.diagnostics.filter { $0.code == ExchangeGraphRule.clinicalRecordAttachmentGraph.rawValue }
        #expect(links.map(\.location) == ["DocumentReference.relatesTo.target"])
    }

    @Test(arguments: RelationshipMutation.allCases, [false, true])
    func malformedRelationshipHasOneShapeFinding(_ mutation: RelationshipMutation, overlapping: Bool) throws {
        typealias Object = [String: Any]
        var bundle = try #require(JSONSerialization.jsonObject(with: golden()) as? Object)
        var entries = try #require(bundle["entry"] as? [Object])
        var attachment = try #require(entries[1]["resource"] as? Object)
        var relations = try #require(attachment["relatesTo"] as? [Object])
        switch mutation {
        case .replaces:
            relations[0]["code"] = "replaces"
        case .extraIdentifier:
            var target = try #require(relations[0]["target"] as? Object)
            target["identifier"] = ["value": "synthetic"]
            relations[0]["target"] = target
        }
        attachment["relatesTo"] = relations
        entries[1]["resource"] = attachment
        bundle["entry"] = entries
        let shape = ExchangeGraphRule.clinicalRecordAttachmentGraph.diagnostic(at: "DocumentReference.relatesTo")
        let checks = ClinicalInspection(select: { written in
            let claims = BundleWrittenEntryChecks.claims(in: try #require(written.object))
            let ids = claims.map { ProfileSnapshotIdentity(package: "fixture", canonical: $0, version: "fixture") }
            return DocumentProfileSelection(direct: ids, imposed: [], unresolvedProfileReferenceIDs: [])
        }, failures: { _, _ in overlapping ? [shape] : [] })
        let proofs = try makeProofs(JSONSerialization.data(withJSONObject: bundle), checks)
        let result = try #require(try proofs.inspectedResult(at: 1))
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.filter { $0.code == shape.code } == [shape])
    }

    @Test
    func anotherRecordsExistingClinicalPrimaryIsRejected() throws {
        typealias Object = [String: Any]
        let other = try CheckedInResources.goldens.data(named: "exporter-clinical-record-r4", withExtension: "json")
        var bundle = try #require(JSONSerialization.jsonObject(with: golden()) as? Object)
        var entries = try #require(bundle["entry"] as? [Object])
        let originalURLs = Set(entries.compactMap { $0["fullUrl"] as? String })
        let second = try #require(JSONSerialization.jsonObject(with: other) as? Object)
        let additions = try #require(second["entry"] as? [Object])
        let foreign = try #require(additions.first?["fullUrl"] as? String)
        try #require(!originalURLs.contains(foreign))
        entries += additions.filter { !originalURLs.contains($0["fullUrl"] as? String ?? "") }
        bundle["entry"] = entries
        _ = try ExchangeGraph(validating: JSONSerialization.data(withJSONObject: bundle), kind: .active)

        var attachment = try #require(entries[1]["resource"] as? Object)
        attachment["relatesTo"] = [["code": "appends", "target": ["reference": foreign]]]
        entries[1]["resource"] = attachment
        bundle["entry"] = entries
        let wrong = try JSONSerialization.data(withJSONObject: bundle)
        let result = WearableProfileValidator.validate(graphJSON: wrong, kind: .active)
        #expect(result.outcome == .invalid)
        #expect(result.diagnostics.contains {
            $0.code == ExchangeGraphRule.mobileExchangeCrossRecordReference.rawValue
                && $0.location == "Bundle.entry[1].resource.relatesTo[0].target.reference"
        })
    }

    @Test
    func throwingSelectorLeavesEntryAvailableForAnotherInspection() throws {
        var calls = 0
        let checks = ClinicalInspection(select: { _ in
            calls += 1
            if calls == 1 { throw CancellationError() }
            return nil
        }, failures: { _, _ in
            Issue.record("Unknown selection reached evaluation")
            return []
        })
        let proofs = try makeProofs(golden(), checks)
        #expect(throws: CancellationError.self) { try proofs.inspectedResult(at: 0) }
        #expect(try proofs.inspectedResult(at: 0)?.outcome == .indeterminate)
        #expect(calls == 2)
    }

    @Test
    func sensorRecordingBypassesClinicalSelector() throws {
        let bytes = try CheckedInResources.goldens.data(named: "heartbeat-series", withExtension: "json")
        let entries = try #require(LosslessJSONValue(parsing: bytes).object?["entry"]?.array)
        let index = try #require(entries.firstIndex { $0.object?["resource"]?.object?["resourceType"]?.string == "DocumentReference" })
        let checks = ClinicalInspection(select: { _ in
            Issue.record("Recording reached clinical selector")
            return nil
        }, failures: { _, _ in
            Issue.record("Recording reached clinical evaluator")
            return []
        })
        let proofs = try makeProofs(bytes, checks)
        #expect(try proofs.inspectedResult(at: index) == nil)
    }

    @Test
    func cancellationDuringEvaluationDiscardsFailure() async throws {
        let bytes = try golden()
        let finding = ExchangeGraphRule.healthkitClinicalFhirRepresentation.diagnostic
        let child = Task {
            var calls = 0
            let checks = ClinicalInspection(select: { written in
                let claims = BundleWrittenEntryChecks.claims(in: try #require(written.object))
                let ids = claims.map { ProfileSnapshotIdentity(package: "fixture", canonical: $0, version: "fixture") }
                return DocumentProfileSelection(direct: ids, imposed: [], unresolvedProfileReferenceIDs: [])
            }, failures: { _, _ in
                calls += 1
                withUnsafeCurrentTask { $0?.cancel() }
                return [finding]
            })
            let proofs = try makeProofs(bytes, checks)
            #expect(throws: CancellationError.self) { try proofs.inspectedResult(at: 0) }
            #expect(calls == 1)
        }
        try await child.value
    }

    private func makeProofs(_ bytes: Data, _ checks: ClinicalInspection) throws -> GraphTargetProfileProofs {
        let graph = try ExchangeGraph(validating: bytes, kind: .active)
        let entries = try #require(LosslessJSONValue(parsing: bytes).object?["entry"]?.array)
        return GraphTargetProfileProofs(
            graph: graph,
            rawEntries: entries,
            requiredCodeSets: [:],
            references: .init(entries: graph.bundle.entry ?? []),
            clinical: checks
        )
    }

    private func checkMutation(after anchor: String, from old: String, to replacement: String, rule: ExchangeGraphRule) throws {
        let bytes = try golden()
        _ = try ExchangeGraph(validating: bytes, kind: .active)
        var text = String(decoding: bytes, as: UTF8.self)
        let anchorRange = try #require(text.range(of: anchor))
        let range = try #require(text.range(of: old, range: anchorRange.upperBound..<text.endIndex))
        text.replaceSubrange(range, with: replacement)
        #expect(throws: ExchangeGraphError.ruleViolation(rule)) {
            try ExchangeGraph(validating: Data(text.utf8), kind: .active)
        }
    }
}

extension ClinicalDocumentCallerTests {
    private func golden() throws -> Data {
        try CheckedInResources.goldens.data(named: "exporter-deployment-clinical-record-attachments", withExtension: "json")
    }
}
#endif
