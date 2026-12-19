//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

extension RequiredBindingEvaluator {
    struct ProviderExtension: Sendable {
        let url: String
        let valueChoice: InheritedInvariantEvaluator.Member

        func evidence(
            in root: Object, table: Table, remaining: inout Int, requiresValue: Bool = false
        ) -> (values: [Occurrence], unresolved: Bool) {
            var values: [Occurrence] = []
            let unresolved = inspect(in: root, table: table, remaining: &remaining, requiresValue: requiresValue) { values.append($0) }
            return (values, unresolved)
        }

        func inspect(
            in root: Object,
            table: Table,
            remaining: inout Int,
            requiresValue: Bool = false,
            record: (Occurrence) -> Void
        ) -> Bool {
            let extensions = InheritedInvariantEvaluator.Member(
                logical: "extension",
                choice: false,
                knownNames: ["extension", "_extension"],
                arms: [.init(name: "extension", repeating: true, wireKind: .object, representation: .object, typeCode: "Extension", shape: nil)]
            )
            guard case .known(let occurrences) = extensions.read(root, remaining: &remaining) else {
                return true
            }
            var located: [InheritedInvariantEvaluator.Located] = []
            for occurrence in occurrences {
                guard let path = AdmissionOccurrencePath().appending(occurrence.index) else {
                    return true
                }
                located.append(.init(indices: path, occurrence: occurrence))
            }
            guard case .known(let selected) = InheritedInvariantEvaluator.selectURLSlice(located, url: url) else {
                return true
            }
            var unresolved = false
            for occurrence in selected {
                let members = occurrence.occurrence.members
                guard members["_valueCode"] == nil, members["extension"] == nil,
                      case .known(let choice) = valueChoice.read(members, remaining: &remaining) else {
                    unresolved = true
                    continue
                }
                if choice.isEmpty {
                    unresolved = unresolved || requiresValue
                    continue
                }
                guard choice.count == 1, choice.first?.hasValue == true, let code = members["valueCode"] else {
                    unresolved = true
                    continue
                }
                record(.init(
                    index: occurrence.occurrence.index,
                    membership: table.primitive(code),
                    matchingCodingIndices: [],
                    unresolvedCodingIndices: []
                ))
            }
            return unresolved
        }
    }

    static func inspectQuantityComparator(
        in root: Object, choice: InheritedInvariantEvaluator.Member, table: Table, remaining: inout Int, record: (Occurrence) -> Void
    ) -> Bool {
        guard case .known(let quantities) = choice.read(root, remaining: &remaining) else {
            return true
        }
        if quantities.isEmpty {
            return false
        }
        guard quantities.count == 1, let quantity = quantities.first, quantity.representation == .object,
              quantity.members["_comparator"] == nil else {
            return true
        }
        guard let code = quantity.members["comparator"] else {
            return false
        }
        guard remaining > 0 else {
            return true
        }
        remaining -= 1
        let occurrence = Occurrence(index: quantity.index, membership: table.primitive(code), matchingCodingIndices: [], unresolvedCodingIndices: [])
        record(occurrence)
        return false
    }
}
