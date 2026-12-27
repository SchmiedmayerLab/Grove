//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveQuestionnaire


@available(iOS 18, macOS 15, watchOS 11, *)
extension EnablementValue {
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
            guard type == "Decimal" || PairRules.integer(value) != nil, let value = PairRules.decimal(value) else {
                return nil
            }
            self = .number(value)
        case "String", "Uri":
            guard let value = value as? String else {
                return nil
            }
            self = type == "Uri" ? .uri(value) : .string(value)
        case "Date", "DateTime", "Time":
            let read = type == "Time" ? EnablementTemporal.time : type == "Date" ? EnablementTemporal.date : EnablementTemporal.dateTime
            guard let temporal = (value as? String).flatMap(read) else {
                return nil
            }
            self = .temporal(temporal, kind: type == "Time" ? .time : type == "Date" ? .date : .dateTime)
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
                unit: quantity["unit"] as? String,
                hasComparator: quantity["comparator"] != nil
            ))
        case "Reference":
            self = .reference((value as? FHIRJSONObject)?["reference"] as? String)
        default:
            self = .other
        }
    }
}
