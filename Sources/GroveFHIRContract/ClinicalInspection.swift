//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//
import Foundation


struct ProfileSnapshotIdentity: Hashable, Sendable {
    let package: String
    let canonical: String
    let version: String

    var inventoryKey: [String] { [package, canonical, version] }
}

struct ClinicalProfileSelection: Hashable, Sendable {
    let direct: [ProfileSnapshotIdentity]
    let imposed: [ProfileSnapshotIdentity]
    let unresolvedProfileReferenceIDs: [Int]

    var evaluationProfiles: [ProfileSnapshotIdentity] {
        var seen: Set<ProfileSnapshotIdentity> = []
        return (direct + imposed).filter { seen.insert($0).inserted }
    }
}

enum ClinicalAttachmentLink {
    case notRequired
    case matched
    case unresolved
    case malformedRelationship
    case wrongPrimary

    var failure: ProducerDiagnostic? {
        switch self {
        case .malformedRelationship:
            ExchangeGraphRule.clinicalRecordAttachmentGraph.diagnostic(at: "DocumentReference.relatesTo")
        case .wrongPrimary:
            ExchangeGraphRule.clinicalRecordAttachmentGraph.diagnostic(at: "DocumentReference.relatesTo.target")
        default:
            nil
        }
    }
}

struct ClinicalInspection {
    let select: (LosslessJSONValue) throws -> ClinicalProfileSelection?
    private let selectionFailures: (LosslessJSONValue, ClinicalProfileSelection) throws -> [ProducerDiagnostic]

    init(
        select: @escaping (LosslessJSONValue) throws -> ClinicalProfileSelection?,
        failures: @escaping (LosslessJSONValue, ProfileSnapshotIdentity) throws -> [ProducerDiagnostic]
    ) {
        self.select = select
        self.selectionFailures = { written, selection in
            var findings: [ProducerDiagnostic] = []
            for identity in selection.evaluationProfiles {
                try Task.checkCancellation()
                findings += try failures(written, identity)
            }
            return findings
        }
    }

    init(
        select: @escaping (LosslessJSONValue) throws -> ClinicalProfileSelection?,
        selectionFailures: @escaping (LosslessJSONValue, ClinicalProfileSelection) throws -> [ProducerDiagnostic]
    ) {
        self.select = select
        self.selectionFailures = selectionFailures
    }

    func inspect(_ written: LosslessJSONValue, claims: [String], link: ClinicalAttachmentLink) throws -> ProfileValidationResult {
        try Task.checkCancellation()
        let selection = try select(written)
        try Task.checkCancellation()
        let linkFailure = link.failure
        var errors = linkFailure.map { [$0] } ?? []
        let pending: ProducerDiagnostic
        if let selection, Set(selection.direct.map { Data($0.canonical.utf8) }) == Set(claims.map { Data($0.utf8) }) {
            let findings = try selectionFailures(written, selection)
            var seen: Set<ProducerDiagnostic> = []
            errors += findings.filter { finding in
                (finding.code != linkFailure?.code || finding.location != linkFailure?.location) && seen.insert(finding).inserted
            }
            pending = WearableProfileValidator.diagnostic("profile.graph-coverage", "DocumentReference", "Clinical proof is incomplete")
        } else {
            pending = WearableProfileValidator.diagnostic("profile.unsupported-claim", "DocumentReference", "No exact clinical selection")
        }
        try Task.checkCancellation()
        var unresolved = [pending]
        if link == .unresolved {
            unresolved.append(WearableProfileValidator.diagnostic(
                "profile.graph-coverage",
                "DocumentReference.relatesTo.target",
                "The clinical attachment target could not be established"
            ))
        }
        return ProfileValidationResult(errors: errors, unresolved: unresolved)
    }
}
