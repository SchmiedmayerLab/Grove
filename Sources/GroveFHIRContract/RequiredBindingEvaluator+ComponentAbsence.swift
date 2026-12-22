//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

extension RequiredBindingEvaluator {
    struct ComponentAbsencePartition: Sendable {
        enum Selection {
            case allowed
            case prohibited
            case unresolved
        }

        struct Pattern: Sendable {
            let system: String
            let code: String
            let prohibited: Bool
        }

        let isOpen: Bool
        let patterns: [Pattern]

        private func selection(_ component: Object) -> Selection {
            for pattern in patterns {
                switch ComponentSlice.selection(component, system: pattern.system, code: pattern.code) {
                case .unresolved:
                    return .unresolved
                case .member:
                    return pattern.prohibited ? .prohibited : .allowed
                case .nonmember:
                    continue
                }
            }
            return isOpen ? .allowed : .unresolved
        }

        func inspect(
            in root: Object, table: Table, remaining: inout Int, detailed: Bool, record: (Occurrence) -> Void
        ) -> Bool {
            let member = StructuralRuleEvaluator.Member(name: "component", repeating: true, wireKind: .object)
            guard case .known(let components) = member.occurrences(in: root, remaining: &remaining) else {
                return true
            }
            var unresolved = false
            for (index, value) in components.enumerated() {
                guard member.wireKind.matches(value), let component = value.object, component["modifierExtension"] == nil,
                      component["_dataAbsentReason"] == nil else {
                    unresolved = true
                    continue
                }
                switch selection(component) {
                case .unresolved:
                    unresolved = true
                case .prohibited:
                    unresolved = unresolved || component["dataAbsentReason"] != nil
                case .allowed:
                    guard let concept = component["dataAbsentReason"] else {
                        continue
                    }
                    guard remaining > 0 else {
                        return true
                    }
                    remaining -= 1
                    record(RequiredBindingEvaluator.evaluate(
                        concept, index: index, kind: .concept, table: table, remaining: &remaining, detailed: detailed
                    ))
                }
            }
            return unresolved
        }
    }
}
