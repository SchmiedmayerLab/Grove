//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation

/// Root constraints on the six HealthKit percentage measurements in the 0.10.0 snapshot.
enum HealthKitPercentDomain {
    private struct Rule: Sendable {
        let id: Int
        let key: String
        let domain: QuantityValueDomain
    }

    private static let rules: [[String]: Rule] = {
        // The Study condition binding leaves these six HealthKit rules unchanged.
        switch GeneratedProfileValidation.coverageSHA256 {
        case "d89a2ce8ee26b67cbe2a479d4c1cabc0282a39445b604a96eb670c1ab0523f8e",
             "a9f69dc2939aa27a359fc999b60cf4d5b829f5f560d2d1c84e2161cdc2f65a3b":
            break
        default:
            return [:]
        }
        let measurements: [(MeasurementContract, Int)] = [
            (HealthKitMeasurementCatalog.atrialFibrillationBurden, 3344), (HealthKitMeasurementCatalog.bloodAlcoholContent, 12908),
            (HealthKitMeasurementCatalog.peripheralPerfusionIndex, 14553), (HealthKitMeasurementCatalog.walkingAsymmetry, 16035),
            (HealthKitMeasurementCatalog.walkingDoubleSupport, 16037), (HealthKitMeasurementCatalog.walkingSteadiness, 16041)
        ]
        var rules: [[String]: Rule] = [:]
        for (measurement, id) in measurements {
            let name = "healthkit-" + measurement.id
            let canonical = "https://grovealliance.org/fhir/healthkit/StructureDefinition/" + name
            guard measurement.profile.value?.url.absoluteString == canonical, let domain = measurement.quantity?.valueDomain,
                  domain.minimum.value == 0, domain.minimum.inclusive, domain.maximum?.value == 100,
                  domain.maximum?.inclusive == true, !domain.integerOnly else {
                continue
            }
            let identity = ["org.grovealliance.fhir.healthkit#0.10.0", canonical, "0.10.0"]
            rules[identity] = Rule(id: id, key: name + "-value-domain-1", domain: domain)
        }
        return rules
    }()

    /// Caller has checked the original modifier context and selected this exact direct profile.
    static func failure(
        _ root: [String: LosslessJSONValue], identity: [String], remaining: inout Int
    ) -> ProducerDiagnostic? {
        guard let rule = rules[identity],
              case .known(let values) = GeneratedProfileValidation.requiredBindingQuantityChoice.read(root, remaining: &remaining),
              values.count == 1, let fields = values.first?.members,
              fields.keys.allSatisfy(["id", "value", "unit", "system", "code"].contains),
              ["id", "unit", "system", "code"].allSatisfy({ fields[$0] == nil || fields[$0]?.string?.isEmpty == false }),
              case .number(let text)? = fields["value"], text.utf8.count <= 64,
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN,
              LosslessJSONValue.number(text).isKept(as: .number(NSDecimalNumber(decimal: value).stringValue)),
              !rule.domain.contains(value) else {
            return nil
        }
        return .init(code: rule.key, reason: "The exact rule \(rule.id) failed", location: "Observation")
    }
}
