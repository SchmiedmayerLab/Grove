//
// This source file is part of the Grove open-source project
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
// SPDX-License-Identifier: MIT
//

extension StructuralRuleEvaluator {
    struct EmptyWalker {
        typealias Located = InheritedInvariantEvaluator.Located
        typealias Occurrence = InheritedInvariantEvaluator.Occurrence

        enum State {
            case present([Located])
            case empty([AdmissionOccurrencePath])
            case unresolved
        }

        private struct ReadKey: Hashable {
            let parent: Int
            let member: Int
            let backingValue: Bool
        }

        private struct PartitionKey: Hashable {
            let read: ReadKey
            let partition: Int
        }

        var remaining = StructuralRuleEvaluator.occurrenceBudget
        var states: [State]
        private var physical: [ReadKey: EmptyRead<[[Occurrence]]>] = [:]
        private var partitions: [PartitionKey: EmptyRead<[[Int?]]>] = [:]

        init(root: [String: LosslessJSONValue]) {
            let occurrence = Occurrence(index: 0, members: root, hasValue: false, representation: .object, shape: nil, typeCode: nil)
            states = [.present([.init(indices: .init(), occurrence: occurrence)])]
        }

        private mutating func read(
            _ key: ReadKey, parents: [Located], member: InheritedInvariantEvaluator.Member
        ) -> EmptyRead<[[Occurrence]]> {
            if let cached = physical[key] {
                return cached
            }
            let result = readAll(parents, member: member, backingValue: key.backingValue)
            physical[key] = result
            return result
        }

        private mutating func readAll(
            _ parents: [Located], member: InheritedInvariantEvaluator.Member, backingValue: Bool
        ) -> EmptyRead<[[Occurrence]]> {
            var groups: [[Occurrence]] = []
            for parent in parents {
                guard remaining > 0, !Task.isCancelled else {
                    return .unresolved
                }
                remaining -= 1
                if backingValue {
                    guard parent.occurrence.representation == .primitive else {
                        return .unresolved
                    }
                    groups.append(parent.occurrence.hasValue
                        ? [.init(index: 0, members: [:], hasValue: true, representation: .scalar, shape: nil, typeCode: nil)] : [])
                } else {
                    guard parent.occurrence.representation != .scalar,
                          case .known(let occurrences) = member.read(parent.occurrence.members, remaining: &remaining) else {
                        return .unresolved
                    }
                    groups.append(occurrences)
                }
            }
            return .known(groups)
        }

        private mutating func classified(
            _ key: PartitionKey, groups: [[Occurrence]]
        ) -> EmptyRead<[[Int?]]> {
            if let cached = partitions[key] {
                return cached
            }
            let partition = GeneratedProfileValidation.emptyOccurrencePartitions[key.partition]
            var all: [[Int?]] = []
            for group in groups {
                guard case .known(let values) = partition.classify(group, remaining: &remaining) else {
                    partitions[key] = .unresolved
                    return .unresolved
                }
                all.append(values)
            }
            partitions[key] = .known(all)
            return .known(all)
        }

        private mutating func selected(
            _ groups: [[Occurrence]], step: EmptyStep, key: ReadKey
        ) -> EmptyRead<[[Occurrence]]> {
            guard let slice = step.slice else {
                return .known(groups)
            }
            if let partition = step.partition {
                guard GeneratedProfileValidation.emptyOccurrencePartitions.indices.contains(partition),
                      GeneratedProfileValidation.emptyOccurrencePartitions[partition].selectors.indices.contains(slice) else {
                    return .unresolved
                }
            }
            // No discriminator is needed when all reached aggregate collections are empty.
            if groups.allSatisfy(\.isEmpty) {
                return .known(groups)
            }
            guard slice >= 0, let partition = step.partition,
                  GeneratedProfileValidation.emptyOccurrencePartitions.indices.contains(partition),
                  case .known(let classified) = classified(.init(read: key, partition: partition), groups: groups) else {
                return .unresolved
            }
            return .known(zip(groups, classified).map { group, matches in
                zip(group, matches).compactMap { occurrence, match in match == slice ? occurrence : nil }
            })
        }

        mutating func resolve(
            _ step: EmptyStep,
            parent: Int,
            onPresent: ((AdmissionOccurrencePath, Int) -> Void)? = nil,
            onOccurrence: ((Located) -> Void)? = nil
        ) -> State {
            guard remaining > 0, states.indices.contains(parent),
                  case .present(let parents) = states[parent], !parents.isEmpty,
                  let memberIndex = step.member, GeneratedProfileValidation.emptyOccurrenceMembers.indices.contains(memberIndex) else {
                return .unresolved
            }
            let key = ReadKey(parent: parent, member: memberIndex, backingValue: step.backingValue)
            let member = GeneratedProfileValidation.emptyOccurrenceMembers[memberIndex]
            guard case .known(let groups) = read(key, parents: parents, member: member),
                  groups.allSatisfy({ step.aggregate.admits($0.count) }),
                  case .known(let selection) = selected(groups, step: step, key: key), remaining > 0,
                  selection.allSatisfy({ step.selected.admits($0.count) }) else {
                return .unresolved
            }
            if selection.allSatisfy(\.isEmpty) {
                return .empty(parents.map(\.indices))
            }
            // A mixture of empty and populated parents cannot supply a whole-rule absence witness.
            guard selection.allSatisfy({ !$0.isEmpty }) else {
                return .unresolved
            }
            var located: [Located] = []
            for (parent, occurrences) in zip(parents, selection) {
                for occurrence in occurrences {
                    guard let indices = parent.indices.appending(occurrence.index) else {
                        return .unresolved
                    }
                    let value = Located(indices: indices, occurrence: occurrence)
                    located.append(value)
                    onOccurrence?(value)
                }
                onPresent?(parent.indices, occurrences.count)
            }
            return .present(located)
        }
    }
}
