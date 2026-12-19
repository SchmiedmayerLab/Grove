//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT

import FHIRPathRuntime
import Foundation

enum AudiogramPanelInvariant {
    private typealias Object = [String: LosslessJSONValue]
    private static let sensitivity = "https://grovealliance.org/fhir/healthkit/StructureDefinition/healthkit-audiogram-sensitivity-test"

    /// The caller has selected the exact snapshot and checked modifier context throughout the original resource.
    static func failure(
        _ root: [String: LosslessJSONValue], remaining: inout Int
    ) throws -> ProducerDiagnostic? {
        try Task.checkCancellation()
        guard #available(iOS 18, macOS 15, watchOS 11, *), root["_component"] == nil,
              let components = root["component"]?.array, components.count <= min(48, remaining) else {
            return nil
        }
        var nodes: [FHIRPathNode] = []
        for component in components {
            try Task.checkCancellation()
            remaining -= 1
            guard let fields = component.object, plain(fields), let code = fields["code"]?.object,
                  let codings = codingNodes(code), let outer = matching(fields, url: sensitivity),
                  !outer.keys.contains(where: { $0.hasPrefix("value") }),
                  let frequency = matching(outer, url: "frequency"), let ear = matching(outer, url: "ear"),
                  let quantity = choice(frequency, "valueQuantity")?.object, plain(quantity), quantity["comparator"] == nil,
                  case .number(let lexeme)? = quantity["value"], let number = exactFrequency(lexeme),
                  let side = choice(ear, "valueCode")?.string, ascii(side) else {
                return nil
            }
            let children: [FHIRPathNode] = [
                .object(["url": .string("frequency"), "valueQuantity": .object(["value": .number(number)])]),
                .object(["url": .string("ear"), "valueCode": .string(side)])
            ]
            nodes.append(.object([
                "code": .object(["coding": .array(codings)]),
                "extension": .array([.object(["url": .string(sensitivity), "extension": .array(children)])])
            ]))
        }
        let passed = try? StaticInvariantPlans.evaluate(
            .object(["component": .array(nodes)]), base64: GeneratedAudiogramInvariant.planBase64, sha256: GeneratedAudiogramInvariant.planSHA256
        )
        try Task.checkCancellation()
        guard passed == false else {
            return nil
        }
        let reason = "The exact root rule \(GeneratedAudiogramInvariant.rule) failed"
        return .init(code: GeneratedAudiogramInvariant.key, reason: reason, location: "Observation")
    }

    private static func plain(_ fields: Object) -> Bool {
        !fields.keys.contains { $0.hasPrefix("_") } && !StructuralRuleEvaluator.hasUnprovedModifierContext(fields)
    }

    private static func ascii(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 256 && text.utf8.allSatisfy { (32...126).contains($0) }
    }

    private static func codingNodes(_ code: Object) -> [FHIRPathNode]? { // swiftlint:disable:this discouraged_optional_collection
        guard plain(code) else {
            return nil
        }
        guard let written = code["coding"] else {
            return []
        }
        guard let values = written.array, values.count <= 8 else {
            return nil
        }
        var nodes: [FHIRPathNode] = []
        for value in values {
            guard let fields = value.object, plain(fields), let system = fields["system"]?.string, ascii(system),
                  let literal = fields["code"]?.string, ascii(literal) else {
                return nil
            }
            nodes.append(.object(["system": .string(system), "code": .string(literal)]))
        }
        return nodes
    }

    private static func matching(_ parent: Object, url: String) -> Object? {
        guard let values = parent["extension"]?.array, values.count <= 32 else {
            return nil
        }
        var selected: Object?
        for value in values {
            guard let fields = value.object, plain(fields), let literal = fields["url"]?.string, ascii(literal) else {
                return nil
            }
            if literal == url {
                guard selected == nil else {
                    return nil
                }
                selected = fields
            }
        }
        return selected
    }

    private static func choice(_ fields: Object, _ name: String) -> LosslessJSONValue? {
        guard fields["extension"] == nil, fields.keys.filter({ $0.hasPrefix("value") }) == [name] else {
            return nil
        }
        return fields[name]
    }

    private static func exactFrequency(_ lexeme: String) -> Decimal? {
        // Bounded ordinary decimal lexemes multiply exactly and truncate inside the FHIRPath Integer range.
        guard lexeme.utf8.count <= 16, !lexeme.contains("e"), !lexeme.contains("E"),
              let value = Decimal(string: lexeme, locale: Locale(identifier: "en_US_POSIX")),
              value >= -2_000_000, value <= 2_000_000 else {
            return nil
        }
        return value
    }
}
