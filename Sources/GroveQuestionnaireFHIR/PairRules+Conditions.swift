//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveQuestionnaire


@available(iOS 18, macOS 15, watchOS 11, *)
extension PairCondition {
    /// Reads a `value[x]` or `answer[x]` element by the type its key names.
    init?(key: String, value: Any) { // swiftlint:disable:this cyclomatic_complexity
        let type = key.hasPrefix("value") ? key.dropFirst("value".count) : key.dropFirst("answer".count)
        switch type {
        case "Boolean":
            guard let value = PairRules.boolean(value) else {
                return nil
            }
            self = .boolean(value)
        case "Decimal", "Integer":
            guard let value = PairRules.decimal(value) else {
                return nil
            }
            self = type == "Integer" ? .integer(value) : .decimal(value)
        case "String", "Uri":
            guard let value = value as? String else {
                return nil
            }
            self = type == "Uri" ? .uri(value) : .string(value)
        case "Date", "DateTime", "Time":
            guard let text = value as? String else {
                return nil
            }
            let temporal = switch type {
            case "Date": PairTemporal.date(text)
            case "DateTime": PairTemporal.dateTime(text)
            default: PairTemporal.time(text)
            }
            guard let temporal else {
                return nil
            }
            self = .temporal(temporal)
        case "Coding":
            guard let coding = value as? FHIRJSONObject else {
                return nil
            }
            self = .coding(system: coding["system"] as? String, code: coding["code"] as? String)
        case "Quantity":
            guard let quantity = value as? FHIRJSONObject else {
                return nil
            }
            self = .quantity(Quantity(
                value: PairRules.decimal(quantity["value"]),
                system: quantity["system"] as? String,
                code: quantity["code"] as? String,
                unit: quantity["unit"] as? String
            ))
        case "Reference":
            self = .reference((value as? FHIRJSONObject)?["reference"] as? String)
        default:
            self = .other
        }
    }
}
