//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime

package enum AudiogramValueInvariants {
    typealias Object = [String: LosslessJSONValue]
    private typealias Rules = (frequency: Int, clampingRange: Int)
    private static let component = arm("component", "BackboneElement")
    private static let extensions = arm("extension", "Extension")

    private static func arm(_ name: String, _ type: String) -> InheritedInvariantEvaluator.Arm {
        .init(name: name, repeating: true, wireKind: .object, representation: .object, typeCode: type, shape: nil)
    }

    /// Inspect an original Extension whose exact snapshot was selected independently by the caller.
    package static func inspectExtension(_ written: LosslessJSONValue, profileIdentity: [String]) throws -> ProfileValidationResult {
        try Task.checkCancellation()
        var remaining = 4096
        var failures: [ProducerDiagnostic] = []
        if profileIdentity.elementsEqual(GeneratedAudiogramValues.profile, by: { $0.utf8.elementsEqual($1.utf8) }),
           GeneratedAudiogramValues.coverage == GeneratedProfileValidation.coverageSHA256, let root = written.object {
            failures = try inspect(root, at: "Extension", rules: GeneratedAudiogramValues.standalone, remaining: &remaining)
        }
        try Task.checkCancellation()
        let pending = ProducerDiagnostic(code: "profile.graph-coverage", reason: "Extension proof remains incomplete", location: "Extension")
        return .init(errors: failures, unresolved: [pending])
    }

    static func panel(_ root: Object, remaining: inout Int) throws -> [ProducerDiagnostic] {
        guard GeneratedAudiogramValues.coverage == GeneratedProfileValidation.coverageSHA256,
              case .known(let components) = component.read(root, remaining: &remaining, allowEmptyObject: false) else {
            return []
        }
        var failures: [ProducerDiagnostic] = []
        for item in components {
            try Task.checkCancellation()
            guard let code = item.members["code"]?.object?["coding"]?.array?.first?.object?["code"]?.string,
                  code.utf8.allSatisfy({ $0 < 128 }), let rules = GeneratedAudiogramValues.components[code],
                  case .member = RequiredBindingEvaluator.ComponentSlice.selection(item.members, system: "http://loinc.org", code: code),
                  case .known(let occurrences) = extensions.read(item.members, remaining: &remaining, allowEmptyObject: false),
                  case .known(let matches) = InheritedInvariantEvaluator.selectURLSlice(
                      occurrences.map { .init(indices: .init(), occurrence: $0) }, url: GeneratedAudiogramValues.profile[1]
                  ), matches.count == 1, let selected = matches.first?.occurrence else {
                continue
            }
            let location = "Observation.component[\(item.index)].extension[\(selected.index)]"
            failures += try inspect(selected.members, at: location, rules: rules, remaining: &remaining)
        }
        return failures
    }

    private static func inspect(_ root: Object, at path: String, rules: Rules, remaining: inout Int) throws -> [ProducerDiagnostic] {
        guard #available(iOS 18, macOS 15, watchOS 11, *), idIsLiteral(root), root.keys.allSatisfy(["id", "url", "extension"].contains),
              root["url"]?.string?.utf8.elementsEqual(GeneratedAudiogramValues.profile[1].utf8) == true,
              case .known(let children) = extensions.read(root, remaining: &remaining, allowEmptyObject: false),
              children.allSatisfy({ $0.members["_url"] == nil && $0.members["url"]?.string?.isEmpty == false }) else {
            return []
        }
        var findings: [ProducerDiagnostic] = []
        for frequency in [true, false] {
            try Task.checkCancellation()
            let name = frequency ? "frequency" : "clampingRange"
            let selected = children.filter { $0.members["url"]?.string?.utf8.elementsEqual(name.utf8) == true }
            let arm = frequency ? "valueQuantity" : "valueRange"
            guard selected.count == 1, let item = selected.first, idIsLiteral(item.members),
                  item.members.keys.allSatisfy(["id", "url", arm].contains),
                  let fields = item.members[arm]?.object,
                  let node = frequency ? quantity(fields) : range(fields) else {
                continue
            }
            let passed = try? StaticInvariantPlans.evaluate(
                node,
                base64: frequency ? GeneratedAudiogramValues.Quantity.planBase64 : GeneratedAudiogramValues.Range.planBase64,
                sha256: frequency ? GeneratedAudiogramValues.Quantity.planSHA256 : GeneratedAudiogramValues.Range.planSHA256
            )
            try Task.checkCancellation()
            if passed == false {
                let key = frequency ? "healthkit-audiogram-frequency-1" : "healthkit-audiogram-clamping-1"
                let reason = "The exact rule \(frequency ? rules.frequency : rules.clampingRange) failed"
                findings.append(.init(code: key, reason: reason, location: "\(path).extension[\(item.index)].\(arm)"))
            }
        }
        return findings
    }

    private static func idIsLiteral(_ fields: Object) -> Bool {
        fields["id"] == nil || fields["id"]?.string?.isEmpty == false
    }

    private static func quantity(_ fields: Object) -> FHIRPathNode? {
        guard idIsLiteral(fields), fields.keys.allSatisfy(["id", "value", "unit", "code", "system"].contains),
              ["system", "code", "unit"].allSatisfy({ fields[$0] == nil || fields[$0]?.string?.isEmpty == false }),
              case .number(let text)? = fields["value"], let number = AudiogramPanelInvariant.boundedDecimal(text) else {
            return nil
        }
        return .object(["value": .number(number)])
    }

    private static func range(_ fields: Object) -> FHIRPathNode? {
        guard !fields.isEmpty, idIsLiteral(fields), fields.keys.allSatisfy(["id", "low", "high"].contains) else {
            return nil
        }
        var bounds: [String: FHIRPathNode] = [:]
        for name in ["low", "high"] {
            if let bound = fields[name] {
                guard let object = bound.object, let node = quantity(object) else {
                    return nil
                }
                bounds[name] = node
            }
        }
        return .object(bounds)
    }
}
