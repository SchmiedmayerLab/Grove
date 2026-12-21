//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

extension InheritedInvariantEvaluator {
    /// All physical occurrences must have an unambiguous literal discriminator.
    struct ComponentPartition: Sendable {
        let closed: Bool
        let shape: Int
        let patterns: [RequiredBindingEvaluator.LiteralConcept]

        func membership(_ coding: RequiredBindingEvaluator.LiteralConcept, selected: Int) -> RequiredBindingEvaluator.Membership {
            for (index, pattern) in patterns.enumerated() {
                if coding.matches(system: pattern.system, code: pattern.code) {
                    return index == selected ? .member : .nonmember
                }
                if coding.differsOnlyInCase(system: pattern.system, code: pattern.code) {
                    return .unresolved
                }
            }
            return closed ? .unresolved : .nonmember
        }
    }

    struct ComponentSelection: Sendable {
        let partition: Int
        let pattern: Int

        func select(_ occurrences: [Occurrence], remaining: inout Int) -> ReadResult {
            let plan = GeneratedProfileValidation.inheritedComponentPartitions[partition]
            var selected: [Occurrence] = []
            for occurrence in occurrences {
                let members = occurrence.members
                guard occurrence.representation == .object,
                      countChildren(members, shape: plan.shape, remaining: &remaining, validateDescendants: true) != nil,
                      let coding = RequiredBindingEvaluator.LiteralConcept.read(members["code"], allowsMDC: true) else {
                    return .unresolved
                }
                switch plan.membership(coding, selected: pattern) {
                case .member:
                    selected.append(.init(
                        index: occurrence.index,
                        members: members,
                        hasValue: occurrence.hasValue,
                        representation: occurrence.representation,
                        shape: occurrence.shape.map { _ in plan.shape },
                        typeCode: occurrence.typeCode
                    ))
                case .nonmember: break
                case .unresolved: return .unresolved
                }
            }
            return .known(selected)
        }
    }

    static func selectURLSlice(_ located: [Located], url: String) -> LocatedResult {
        var selected: [Located] = []
        for occurrence in located {
            guard let written = extensionSliceURL(occurrence.occurrence) else {
                return .unresolved
            }
            if written.utf8.elementsEqual(url.utf8) {
                selected.append(occurrence)
            }
        }
        return .known(selected)
    }

    static func extensionSliceURL(_ occurrence: Occurrence) -> String? {
        guard occurrence.representation == .object, occurrence.members["_url"] == nil,
              let text = occurrence.members["url"]?.string, literalAbsoluteURL(text) else {
            return nil
        }
        return text
    }

    static func isLiteralUntypedIdentifier(_ members: [String: LosslessJSONValue]) -> Bool {
        guard members.count == 2, let system = members["system"]?.string, literalAbsoluteURL(system),
              let value = members["value"]?.string else {
            return false
        }
        let bytes = value.utf8.prefix(257)
        return !bytes.isEmpty && bytes.count <= 256 && bytes.allSatisfy { (33...126).contains($0) }
    }

    static func literalAbsoluteURL(_ text: String) -> Bool {
        guard text.utf8.prefix(4097).count <= 4096,
              text.utf8.allSatisfy({ $0.isASCIIAlphaNumeric || "-._~:/?#@!$&'()*+,;=".utf8.contains($0) }),
              text.utf8.filter({ $0 == 35 }).count <= 1,
              text.hasPrefix("https://") || text.hasPrefix("http://") else {
            return false
        }
        let host = text.dropFirst(text.hasPrefix("https://") ? 8 : 7).prefix { !"/?#".contains($0) }
        return !host.isEmpty && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            guard let first = label.utf8.first, let last = label.utf8.last else {
                return false
            }
            return first.isASCIIAlphaNumeric && last.isASCIIAlphaNumeric
                && label.utf8.allSatisfy { $0.isASCIIAlphaNumeric || $0 == 45 }
        }
    }
}
