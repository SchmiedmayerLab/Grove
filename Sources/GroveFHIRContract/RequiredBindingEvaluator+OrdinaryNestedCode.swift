//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

extension RequiredBindingEvaluator {
    enum NestedPrimitiveBinding: Sendable, Equatable {
        case deviceUDI, deviceName, deviceApplicationName, provenanceRole, provenanceIdentifierUse, bundleIdentifierUse

        var parents: [String] {
            switch self {
            case .deviceUDI: ["udiCarrier"]
            case .deviceName, .deviceApplicationName: ["deviceName"]
            case .provenanceRole: ["entity"]
            case .provenanceIdentifierUse: ["entity", "what", "identifier"]
            case .bundleIdentifierUse: ["identifier"]
            }
        }

        var path: String { self == .deviceApplicationName ? "deviceName:applicationName" : parents.joined(separator: ".") }
        var requiresValue: Bool { self == .deviceName || self == .deviceApplicationName || self == .provenanceRole }
        var repeatsRoot: Bool { self != .bundleIdentifierUse }

        func knownMembers(_ object: Object, position: Int) -> Bool {
            let allowed: Set<String>
            switch parents[position] {
            case "udiCarrier":
                allowed = [
                    "id", "deviceIdentifier", "_deviceIdentifier", "issuer", "_issuer", "jurisdiction", "_jurisdiction",
                    "carrierAIDC", "_carrierAIDC", "carrierHRF", "_carrierHRF", "entryType", "_entryType"
                ]
            case "deviceName": allowed = ["id", "name", "_name", "type", "_type"]
            case "entity": allowed = ["id", "role", "_role", "what", "agent"]
            case "what": allowed = ["id", "reference", "_reference", "type", "_type", "identifier", "display", "_display"]
            default: allowed = ["id", "use", "_use", "type", "system", "_system", "value", "_value", "period", "assigner"]
            }
            return object.keys.allSatisfy(allowed.contains) && object.keys.contains { $0 != "id" }
                && (object["id"] == nil || object["id"]?.string?.isEmpty == false)
        }

        func location(_ index: Int, leaf: String, resourceType: String) -> String {
            let names = parents
            let first = names[0] + (repeatsRoot ? "[\(index)]" : "")
            return ([resourceType, first] + Array(names.dropFirst()) + [leaf]).joined(separator: ".")
        }
    }
}

extension RequiredBindingEvaluator.Field {
    private func ordinaryNestedParents(
        in root: RequiredBindingEvaluator.Object,
        binding: RequiredBindingEvaluator.NestedPrimitiveBinding,
        remaining: inout Int,
        optionalRoot: Bool
    ) -> (parents: [RequiredBindingEvaluator.NestedPrimitiveParent], unresolved: Bool) {
        var parents: [RequiredBindingEvaluator.NestedPrimitiveParent] = [(root, [])]
        var unresolved = false
        for (position, name) in binding.parents.enumerated() {
            var children: [RequiredBindingEvaluator.NestedPrimitiveParent] = []
            let repeating = position == 0 && binding.repeatsRoot
            let member = StructuralRuleEvaluator.Member(name: name, repeating: repeating, wireKind: .object)
            for parent in parents {
                guard remaining > 0, !Task.isCancelled,
                      case .known(let values) = member.occurrences(in: parent.members, remaining: &remaining) else {
                    unresolved = true
                    continue
                }
                if values.isEmpty {
                    unresolved = unresolved || position != 0 || !optionalRoot
                }
                for (index, value) in values.enumerated() {
                    guard member.wireKind.matches(value), let object = value.object,
                          !StructuralRuleEvaluator.hasUnprovedModifierContext(object),
                          binding.knownMembers(object, position: position) else {
                        unresolved = true
                        continue
                    }
                    children.append((object, repeating ? parent.indices + [index] : parent.indices))
                }
            }
            parents = children
        }
        return (parents, unresolved)
    }

    func inspectOrdinaryNestedCode(
        in root: RequiredBindingEvaluator.Object,
        table: RequiredBindingEvaluator.Table,
        remaining: inout Int,
        mode: RequiredBindingEvaluator.InspectionMode,
        record: (RequiredBindingEvaluator.Occurrence) -> Void
    ) -> Bool {
        guard let binding = nestedPrimitive, remaining > 0, !StructuralRuleEvaluator.hasUnprovedModifierContext(root) else {
            return true
        }
        let resolution = ordinaryNestedParents(in: root, binding: binding, remaining: &remaining, optionalRoot: mode.optionalRoot)
        var unresolved = resolution.unresolved
        var selected = false
        for parent in resolution.parents {
            guard remaining > 0, !Task.isCancelled else {
                return true
            }
            if binding == .deviceApplicationName {
                guard parent.members["_type"] == nil, let code = parent.members["type"],
                      table.primitive(code) != .unresolved else {
                    unresolved = true
                    continue
                }
                // DeviceProfileValidation selects the same single literal type discriminator.
                guard DeviceProfileValidation.matchesLiteralNameType(code, code: "user-friendly-name") else {
                    continue
                }
            }
            selected = true
            let located: RequiredBindingEvaluator.NestedPrimitiveParent = (parent.members, parent.indices.isEmpty ? [0] : parent.indices)
            // Optional leaf absence needs the complete original resource's known modifier context.
            // Present values still use the same lexical membership check when the context is unknown.
            unresolved = inspectNestedPrimitiveCode(
                in: located,
                required: binding.requiresValue || !mode.optionalLeaf,
                table: table,
                remaining: &remaining,
                record: record
            ) || unresolved
        }
        return unresolved || (binding == .deviceApplicationName && !selected)
    }
}
