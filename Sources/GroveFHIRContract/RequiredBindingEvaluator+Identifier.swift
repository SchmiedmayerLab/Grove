//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

extension RequiredBindingEvaluator {
    struct IdentifierUseCollection {
        struct Entry {
            let identifier: Object?
            let use: Occurrence?
        }

        let tableIndex: Int
        let entries: [Entry]
        let unresolved: Bool

        init(in root: Object, table: Table, tableIndex: Int, remaining: inout Int) {
            self.tableIndex = tableIndex
            let member = StructuralRuleEvaluator.Member(name: "identifier", repeating: true, wireKind: .object)
            guard case .known(let values) = member.occurrences(in: root, remaining: &remaining) else {
                self.entries = []
                self.unresolved = true
                return
            }
            self.entries = values.enumerated().map { index, value in
                guard member.wireKind.matches(value), let identifier = value.object, Self.literalIdentifier(identifier) else {
                    return Entry(identifier: nil, use: nil)
                }
                let membership: Membership
                if identifier["_use"] != nil {
                    membership = .unresolved
                } else if let use = identifier["use"] {
                    membership = table.primitive(use)
                } else {
                    return Entry(identifier: identifier, use: nil)
                }
                return Entry(identifier: identifier, use: .init(
                    index: index, membership: membership, matchingCodingIndices: [], unresolvedCodingIndices: []
                ))
            }
            self.unresolved = false
        }

        static func literalIdentifier(_ object: Object) -> Bool {
            Set(object.keys).isSubset(of: ["id", "use", "_use", "type", "system", "value", "period", "assigner"])
        }

        func evidence(slice: IdentifierSlice?) -> (values: [Occurrence], unresolved: Bool) {
            var results: [Occurrence] = []
            var unknown = unresolved
            for entry in entries {
                guard let identifier = entry.identifier else {
                    unknown = true
                    continue
                }
                if let slice {
                    switch slice.selection(identifier) {
                    case .unresolved:
                        unknown = true
                        continue
                    case .nonmember:
                        continue
                    case .member:
                        break
                    }
                }
                if let use = entry.use {
                    results.append(use)
                }
            }
            return (results, unknown)
        }
    }
}
