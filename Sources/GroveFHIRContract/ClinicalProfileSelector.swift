//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

import Foundation

/// A selector over the exact package and snapshot identities supplied by the reviewed catalog generator.
struct ClinicalProfileSelector: Sendable {
    private let modes: [ClinicalProfileSelection]

    init?(modes: [ClinicalProfileSelection]) {
        guard modes.count == 5, Set(modes).count == modes.count else {
            return nil
        }
        let clinical = ExchangeGraph.canonicalStrings([Profile.groveClinicalRecordDocument, Profile.groveClinicalRecordAttachment])
        var claimSets: Set<Set<Data>> = []
        for mode in modes {
            let claims = mode.direct.map(\.canonical)
            let literalSet = Set(claims.map { Data($0.utf8) })
            guard !claims.isEmpty, literalSet.count == claims.count,
                  claims.contains(where: clinical.contains), BundleWrittenEntryChecks.matchesMode(claims, type: "DocumentReference"),
                  claimSets.insert(literalSet).inserted,
                  Set(mode.imposed).count == mode.imposed.count,
                  mode.evaluationProfiles.allSatisfy({ identity in
                      identity.inventoryKey.allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy { $0 < 128 } }
                  }),
                  Set(mode.unresolvedProfileReferenceIDs).count == mode.unresolvedProfileReferenceIDs.count,
                  mode.unresolvedProfileReferenceIDs.allSatisfy({ $0 >= 0 }) else {
                return nil
            }
        }
        self.modes = modes
    }

    func select(_ written: LosslessJSONValue) throws -> ClinicalProfileSelection? {
        try Task.checkCancellation()
        guard let root = written.object,
              root["resourceType"]?.string?.utf8.elementsEqual("DocumentReference".utf8) == true,
              root["_resourceType"] == nil, !StructuralRuleEvaluator.hasUnprovedModifierContext(root),
              let meta = root["meta"]?.object, !StructuralRuleEvaluator.hasUnprovedModifierContext(meta) else {
            return nil
        }
        let claims = BundleWrittenEntryChecks.claims(in: root)
        guard !claims.isEmpty, claims.allSatisfy({ $0.utf8.allSatisfy { $0 < 128 } }) else {
            return nil
        }
        let literalSet = Set(claims.map { Data($0.utf8) })
        let selected = modes.first { mode in
            mode.direct.count == claims.count && Set(mode.direct.map { Data($0.canonical.utf8) }) == literalSet
        }
        try Task.checkCancellation()
        return selected
    }
}
