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
        private lazy var discriminators = entries.map { entry in
            entry.identifier.flatMap { RequiredBindingEvaluator.literalConceptDiscriminator($0["type"]) }
        }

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

        mutating func inspect(slice: IdentifierSlice?, record: (Occurrence) -> Void) -> Bool {
            let selectedDiscriminators = slice == nil ? [] : discriminators
            var unknown = unresolved
            for (index, entry) in entries.enumerated() {
                guard entry.identifier != nil else {
                    unknown = true
                    continue
                }
                if let slice {
                    switch selectedDiscriminators[index]?.membership(system: slice.system, code: slice.code) ?? .unresolved {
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
                    record(use)
                }
            }
            return unknown
        }
    }
}
