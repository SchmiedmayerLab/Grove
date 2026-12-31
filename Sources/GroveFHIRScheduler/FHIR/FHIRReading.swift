//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRModelsExtensions
import Foundation
import ModelsR4


/// Why the scheduler doesn't support a resource.
struct UnsupportedFormat: Error {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRPrimitive {
    /// The value, if the primitive has one and nothing else that could change its meaning.
    func plainValue(_ name: String) throws(UnsupportedFormat) -> PrimitiveType {
        guard let value, !hasPrimitiveData else {
            throw UnsupportedFormat("\(name) has no value, or an extension that isn't supported.")
        }
        return value
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRTypeWithExtensions {
    /// All extensions with a URL.
    ///
    /// This only compares the URLs. FHIR doesn't allow anything else in them, but FHIRModels would read an id and then treat the URL as another one.
    func extensions(named url: FHIRPrimitive<FHIRURI>) -> [ModelsR4.Extension] {
        `extension`?.filter { $0.url.value == url.value } ?? []
    }

    /// The only extension with a URL, or `nil` if there is none.
    func onlyExtension(_ url: FHIRPrimitive<FHIRURI>) throws(UnsupportedFormat) -> ModelsR4.Extension? {
        let extensions = extensions(named: url)
        guard extensions.count <= 1 else {
            throw UnsupportedFormat("The extension \(url.value?.description ?? "") appears more than once.")
        }
        return extensions.first
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalDate {
    /// Creates a date from a complete FHIR date, or `nil` if it is incomplete or doesn't exist.
    init?(_ date: FHIRDate) {
        guard let month = date.month, let day = date.day else {
            return nil
        }
        self.init(year: date.year, month: Int(month), day: Int(day))
    }

    /// Creates a date from a `dateTime` that contains nothing but a complete date.
    init?(_ date: DateTime) {
        guard date.time == nil, date.timeZone == nil else {
            return nil
        }
        self.init(date.date)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension LocalTime {
    /// Creates a time from a FHIR time in the form `09:00:00`, or `nil` if it has fractions of a second or is a leap second.
    init?(_ time: FHIRTime) {
        let second = (time.second as NSDecimalNumber).intValue
        // A time that wasn't read from text has no original one.
        guard Decimal(second) == time.second, time.originalSecondsString?.utf8.count ?? 2 == 2 else {
            return nil
        }
        self.init(hour: Int(time.hour), minute: Int(time.minute), second: second)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension FHIRTime {
    /// The second in whole milliseconds. Further digits are cut off.
    fileprivate var millisecondsOfMinute: Int64 {
        var second = second
        // FHIRModels reads a wrong second if there are more than 17 digits after the point.
        if let text = originalSecondsString, text.utf8.count > 20, let firstDigits = Decimal(string: String(text.prefix(6))) {
            second = firstDigits
        }
        return ((second * 1000).roundedDown as NSDecimalNumber).int64Value
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension DateTime {
    /// The point in time, or `nil` if this has no complete date, no time or no UTC offset. Many platforms can't read a leap second, so it is `nil` too.
    var pointInTime: PointInTime? {
        guard let day = LocalDate(date), let time, let timeZone else {
            return nil
        }
        let milliseconds = time.millisecondsOfMinute
        guard milliseconds < 60_000 else {
            return nil
        }
        let seconds = Int64(time.hour) * 3600 + Int64(time.minute) * 60 - Int64(timeZone.secondsFromGMT())
        return PointInTime(milliseconds: (day.dayNumber * 86_400 + seconds) * 1000 + milliseconds)
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension Reference {
    /// The id of a `ServiceRequest`, if that is what the reference names. A server can add its address and a version.
    var serviceRequestID: String? {
        guard var parts = reference?.value?.string.split(separator: "/", omittingEmptySubsequences: false).map(String.init) else {
            return nil
        }
        // The end is unambiguous, because an id can't be `_history`, but it can be `ServiceRequest`.
        if parts.dropLast().last == "_history", parts.removeLast().isFHIRID {
            parts.removeLast()
        }
        guard let id = parts.popLast(), id.isFHIRID, parts.last == "ServiceRequest" else {
            return nil
        }
        return id
    }
}


@available(iOS 18, macOS 15, watchOS 11, *)
extension TaskIdentifier {
    init?(_ identifier: Identifier) {
        guard let system = identifier.system?.value?.description, let value = identifier.value?.value?.string else {
            return nil
        }
        self.init(system: system, value: value)
    }

    func checkCharacters() throws(UnsupportedFormat) {
        guard Self.isValid(system), Self.isValid(value) else {
            throw UnsupportedFormat("The identifier contains characters that aren't allowed.")
        }
    }
}


extension Decimal {
    /// The whole number that isn't larger, for a number that isn't negative.
    var roundedDown: Decimal {
        var value = self
        var result = Decimal()
        NSDecimalRound(&result, &value, 0, .down)
        return result
    }
}


extension String {
    /// Whether this is a valid id of a FHIR resource.
    var isFHIRID: Bool {
        (1...64).contains(utf8.count) && utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                UInt8(ascii: "-"), UInt8(ascii: "."):
                true
            default:
                false
            }
        }
    }

    /// Whether every platform keeps this text exactly as it is when it is used as a URI. Some of them escape other characters.
    var isCanonicalURI: Bool {
        !isEmpty && utf8.allSatisfy { (0x21...0x7E).contains($0) } && URL(string: self)?.absoluteString == self
    }

    /// Whether this has the form of a FHIR `code`: it isn't empty, and has no spaces except single ones between words.
    var isFHIRCode: Bool {
        !isEmpty && split(separator: " ", omittingEmptySubsequences: false).allSatisfy { word in
            !word.isEmpty && !word.unicodeScalars.contains { $0.properties.isWhitespace || $0.value < 0x20 }
        }
    }

    /// Whether this has the form of a BCP 47 language tag, such as `en` or `en-US`.
    var isLanguageTag: Bool {
        split(separator: "-", omittingEmptySubsequences: false).allSatisfy { part in
            (1...8).contains(part.utf8.count) && part.utf8.allSatisfy { byte in
                (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
            }
        }
    }
}
