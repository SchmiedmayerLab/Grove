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

    private static let entryKeyURL = Canonicals.entryKey.value?.url.absoluteString ?? ""
    private static let entryKeyProfile = ["org.grovealliance.fhir.mobile#0.10.0", entryKeyURL, "0.10.0"]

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

    private static func matchesEntryKey(_ object: [String: LosslessJSONValue]) -> Bool {
        !entryKeyURL.isEmpty && object["url"]?.string?.utf8.elementsEqual(entryKeyURL.utf8) == true
    }

    /// Runs the generated Extension rules only for the already selected original key occurrence.
    static func entryKeyStructure(
        in entry: [String: LosslessJSONValue]
    ) -> (offset: Int, structure: StructuralProfileEvidence)? {
        guard !StructuralRuleEvaluator.hasUnprovedModifierContext(entry),
              entry["_extension"] == nil, let extensions = entry["extension"]?.array,
              let (offset, item) = extensions.enumerated().first(where: { _, item in
                  item.object.map(matchesEntryKey) ?? false
              }),
              StructuralRuleEvaluator.modifierContextIsKnown(item),
              let structure = StructuralRuleEvaluator.evaluateExtension(item, profileIdentity: entryKeyProfile) else {
            return nil
        }
        return (offset, structure)
    }

    /// Checks decidable faults in the literal entry key even when ModelsR4 cannot decode its value.
    static func entryKeyFailure(_ written: LosslessJSONValue, at index: Int) -> ProducerDiagnostic? {
        guard !entryKeyURL.isEmpty, let entry = written.object,
              !StructuralRuleEvaluator.hasUnprovedModifierContext(entry), let extensions = entry["extension"]?.array else {
            return nil
        }
        for (offset, item) in extensions.enumerated() {
            guard let members = item.object,
                  members["_url"].map({ $0.object != nil }) ?? true,
                  matchesEntryKey(members),
                  let identifier = members["valueIdentifier"]?.object else {
                continue
            }
            let nested = members["extension"]?.array?.isEmpty == false
            let invalidPrimitive = switch identifier["value"] {
            case nil, .null, .string: false
            default: true
            }
            guard nested || invalidPrimitive, StructuralRuleEvaluator.modifierContextIsKnown(item) else { continue }
            let location = "Bundle.entry[\(index)].extension[\(offset)]"
            if invalidPrimitive {
                return .init(
                    code: "profile.generated-structural",
                    reason: "FHIR Identifier.value must be a string",
                    location: location + ".valueIdentifier.value"
                )
            }
            if let evidence = StructuralRuleEvaluator.evaluateExtension(item, profileIdentity: entryKeyProfile),
               let rule = GeneratedProfileValidation.inheritedExtensionRootProfiles[entryKeyProfile]?.checks.first(where: {
                   if case .extensionXOR = $0.predicate {
                       return true
                   }
                   return false
               }),
               evidence.invariantFindings.contains(where: { $0.rule.id == rule.id && !$0.passed }) {
                return .init(code: "ext-1", reason: "An Extension cannot contain both nested extensions and a value", location: location)
            }
        }
        return nil
    }
}


extension BundleRuleEvidence {
    struct ReferenceAbsenceGroup: Sendable {
        enum Scope: Sendable {
            case root
            case identifier
            case entry
        }

        let scope: Scope
        let member: String
        let references: [ReferenceObligation.Reference]

        func isAbsent(in root: [String: LosslessJSONValue]) -> Bool {
            func missing(_ member: String, in object: [String: LosslessJSONValue]) -> Bool {
                object[member] == nil && object["_" + member] == nil
            }

            switch scope {
            case .root:
                return missing(member, in: root)
            case .identifier:
                if missing("identifier", in: root) {
                    return true
                }
                guard root["_identifier"] == nil, let identifier = root["identifier"]?.object else {
                    return false
                }
                return missing(member, in: identifier)
            case .entry:
                guard root["_entry"] == nil, let entries = root["entry"]?.array, !entries.isEmpty else {
                    return false
                }
                return entries.allSatisfy { entry in
                    guard let object = entry.object else {
                        return false
                    }
                    return missing(member, in: object)
                }
            }
        }
    }

    struct PrimitiveReferenceCheck: Sendable {
        enum Scope: Sendable {
            case root
            case entryFullURL
        }

        let scope: Scope
        let member: String
        let ruleID: Int
        let reference: ReferenceObligation.Reference

        func established(
            in root: [String: LosslessJSONValue],
            findings: [Finding],
            checkedEntryURLs: [String?] = []
        ) -> Bool {
            guard findings.contains(where: { $0.rule.id == ruleID && $0.status == .verified }) else {
                return false
            }
            // Extensions on the primitive create separate datatype obligations.
            switch scope {
            case .root:
                return root["_" + member] == nil && root[member]?.string != nil
            case .entryFullURL:
                guard root["_entry"] == nil, let written = root["entry"]?.array, !written.isEmpty,
                      written.count == checkedEntryURLs.count else {
                    return false
                }
                // Graph validation established the decoded deterministic UUID URNs.
                // Require byte equality to establish the same claim for the original string.
                return zip(written, checkedEntryURLs).allSatisfy { entry, expected in
                    guard let object = entry.object, object["_" + member] == nil,
                          let raw = object[member]?.string, let expected else {
                        return false
                    }
                    return raw.utf8.elementsEqual(expected.utf8)
                }
            }
        }
    }
}
