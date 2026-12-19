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
package import Foundation

/// An opt-in record of the small set of typed predicates mapped to the pinned rule inventory.
/// Missing outcomes and every other inventory rule or reference remain unresolved.
package struct HeartRateRuleEvidence: Equatable, Sendable {
    package typealias Rule = ProfileRuleIdentity

    package enum Check: String, Hashable, Sendable {
        case statusMinimum, statusMaximum, statusBinding
        case primaryPattern, sliceMinimum, sliceMaximum, sliceSystem, sliceCode
        case obs6, mobileResult, vs2
    }

    struct ProfileMapping: Sendable {
        let identity: [String]
        let rules: [Check: Rule]
    }

    package struct Finding: Equatable, Sendable {
        package let rule: Rule
        package let passed: Bool
        /// The zero-based source Coding indices inspected for the primary pattern/slice.
        package let matchingSourceIndices: [Int]
    }

    package struct Profile: Equatable, Sendable {
        package let identity: [String]
        package let findings: [Check: Finding]
        /// The inventory contains additional unmapped obligations and unresolved references.
        package var complete: Bool { false }
        package var outcome: ProfileValidationResult.Outcome {
            findings.values.contains { !$0.passed } ? .invalid : .indeterminate
        }
    }

    struct Recorder {
        private var checks: [Check: Bool] = [:]
        private var matchingSourceIndices: [Int] = []
        var modelPreserved = false

        private static func nonemptyObjectOrMissing(_ value: LosslessJSONValue?) -> Bool {
            value == nil || value?.object?.isEmpty == false
        }

        mutating func recordStatus(admitted: Bool, typedStatus: String?, root: [String: LosslessJSONValue]) {
            // A literal status is a single occurrence. Primitive metadata and undecodable shapes defer.
            guard root["_status"] == nil, let written = root["status"]?.string, !written.isEmpty,
                  typedStatus?.utf8.elementsEqual(written.utf8) == true else {
                return
            }
            let statusCardinality = GeneratedProfileValidation.heartRate.status
            checks[.statusMinimum] = statusCardinality.minimum <= 1
            checks[.statusMaximum] = statusCardinality.maximum.map { 1 <= $0 } ?? true
            checks[.statusBinding] = admitted
        }

        mutating func recordPrimary(typedMatches: [Int], written: LosslessJSONValue?, typedCount: Int, primary: CodingContract) {
            guard let concept = written?.object, !concept.isEmpty else {
                return
            }
            let codings: [LosslessJSONValue]
            if let coding = concept["coding"] {
                guard let array = coding.array, !array.isEmpty, array.count == typedCount,
                      array.allSatisfy(ScalarObservationProfileValidation.isLiteralCoding) else {
                    return
                }
                codings = array
            } else {
                guard typedCount == 0 else {
                    return
                }
                codings = []
            }
            let matching = codings.indices.filter {
                codings[$0].object?["system"]?.string?.utf8.elementsEqual(primary.system.utf8) == true
                    && codings[$0].object?["code"]?.string?.utf8.elementsEqual(primary.code.utf8) == true
            }
            guard matching == typedMatches else {
                return
            }
            matchingSourceIndices = matching
            let slice = GeneratedProfileValidation.heartRate.codeSlice
            checks[.primaryPattern] = !matching.isEmpty
            checks[.sliceMinimum] = slice.minimum <= matching.count
            checks[.sliceMaximum] = slice.maximum.map { matching.count <= $0 } ?? true
            if !matching.isEmpty {
                checks[.sliceSystem] = matching.allSatisfy {
                    codings[$0].object?["system"]?.string?.utf8.elementsEqual(primary.system.utf8) == true
                }
                checks[.sliceCode] = matching.allSatisfy {
                    codings[$0].object?["code"]?.string?.utf8.elementsEqual(primary.code.utf8) == true
                }
            }
        }

        mutating func recordResult(mobile: Bool, exclusive: Bool, vital: Bool, root: [String: LosslessJSONValue]) {
            // Ordinary direct-quantity shape only. Component/member evaluation and other choices
            // need their own occurrence proof before these rules can receive an outcome.
            guard root["component"] == nil, root["hasMember"] == nil,
                  root.keys.filter({ $0.hasPrefix("value") || $0.hasPrefix("_value") }).allSatisfy({ $0 == "valueQuantity" }),
                  Self.nonemptyObjectOrMissing(root["valueQuantity"]), Self.nonemptyObjectOrMissing(root["dataAbsentReason"]) else {
                return
            }
            checks[.mobileResult] = mobile
            checks[.obs6] = exclusive
            checks[.vs2] = vital
        }

        func result(original: Data, adapter: ScalarObservationProfileValidation.Adapter) -> HeartRateRuleEvidence {
            let facts = GeneratedProfileValidation.heartRate
            let adapterCanonical: String?
            switch adapter {
            case .mobile: adapterCanonical = nil
            case .healthKit: adapterCanonical = facts.healthKitProfile
            case .withings: adapterCanonical = facts.withingsProfile
            }
            let selected = [facts.mobileProfile] + facts.imposedProfiles + facts.inheritedProfiles + [adapterCanonical].compactMap { $0 }
            let profiles = GeneratedProfileValidation.heartRateRuleMappings.filter { selected.contains($0.identity[1]) }.map { mapping in
                var executed: [Check: Finding] = [:]
                if modelPreserved {
                    for (check, rule) in mapping.rules {
                        if let passed = checks[check] {
                            let indices: [Int]
                            switch check {
                            case .primaryPattern, .sliceMinimum, .sliceMaximum, .sliceSystem, .sliceCode: indices = matchingSourceIndices
                            default: indices = []
                            }
                            executed[check] = Finding(rule: rule, passed: passed, matchingSourceIndices: indices)
                        }
                    }
                }
                return Profile(identity: mapping.identity, findings: executed)
            }
            return HeartRateRuleEvidence(
                observationSHA256: Data(SHA256.hash(data: original)),
                inventorySHA256: GeneratedProfileValidation.coverageSHA256,
                profiles: profiles
            )
        }
    }

    package let observationSHA256: Data
    package let inventorySHA256: String
    package let profiles: [Profile]
}
