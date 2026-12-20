//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation

/// Written occurrence checks needed in addition to the typed graph checks.
enum BundleWrittenEntryChecks {
    struct IdentifierPair: Hashable {
        let system: Data
        let value: Data
    }

    static func claims(in resource: [String: LosslessJSONValue]) -> [String] {
        guard let meta = resource["meta"]?.object,
              meta["_profile"] == nil,
              let values = meta["profile"]?.array, !values.isEmpty else {
            return []
        }
        // Primitive metadata can describe an additional occurrence without a value.
        // Only a complete array of concrete canonicals supports this positive proof.
        let claims = values.compactMap(\.string)
        guard claims.count == values.count, claims.allSatisfy({ !$0.isEmpty }),
              Set(claims.map { Data($0.utf8) }).count == claims.count else {
            return []
        }
        return claims
    }

    /// The exact direct profile modes in the pinned exchange catalog.
    static func matchesMode(_ claims: [String], type: String) -> Bool {
        let modes: [[String]]
        switch type {
        case "DocumentReference":
            modes = ProfileClaims.documentProfileModes.map { ExchangeGraph.canonicalStrings($0.profiles) }
        case "Device":
            modes = ProfileClaims.deviceProfileModes.map { ExchangeGraph.canonicalStrings($0.profiles) }
        case "QuestionnaireResponse":
            modes = ProfileClaims.questionnaireResponseProfileModes.map { ExchangeGraph.canonicalStrings($0.profiles) }
        case "Provenance":
            modes = ExchangeGraph.canonicalStrings(ProfileClaims.activeProvenanceProfiles).map { [$0] }
        default:
            guard let expected = ProfileClaims.adapterOnlyOutputProfiles[type] else {
                return false
            }
            modes = [ExchangeGraph.canonicalStrings([expected])]
        }
        let written = Set(claims.map { Data($0.utf8) })
        return modes.contains { mode in
            mode.count == claims.count && Set(mode.map { Data($0.utf8) }) == written
        }
    }

    static func identifier(in members: [String: LosslessJSONValue], url: String) -> IdentifierPair? {
        guard let extensions = members["extension"]?.array else {
            return nil
        }
        var matches: [[String: LosslessJSONValue]] = []
        for item in extensions {
            guard let object = item.object, let writtenURL = object["url"]?.string, !writtenURL.isEmpty else {
                return nil
            }
            // FHIRPath extension(url) compares the primitive value. Its _url metadata never
            // distinguishes two occurrences of the same extension URL.
            if writtenURL.utf8.elementsEqual(url.utf8) {
                matches.append(object)
            }
        }
        guard matches.count == 1, let element = matches.first,
              element["extension"] == nil,
              Set(element.keys.filter { $0.hasPrefix("value") || $0.hasPrefix("_value") }) == ["valueIdentifier"],
              let identifier = element["valueIdentifier"]?.object,
              identifier["_system"] == nil, identifier["_value"] == nil,
              let system = identifier["system"]?.string, !system.isEmpty,
              let value = identifier["value"]?.string, !value.isEmpty else {
            return nil
        }
        return IdentifierPair(system: Data(system.utf8), value: Data(value.utf8))
    }
}
