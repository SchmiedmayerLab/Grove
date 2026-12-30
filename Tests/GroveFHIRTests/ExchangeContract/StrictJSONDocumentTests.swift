//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveFHIRContract
import Testing


struct StrictJSONDocumentTests {
    @Test(arguments: [
        #"{"\u00e9":1,"e\u0301":2}"#,
        #"{"currentKeyID":1,"current\u212aeyID":2}"#
    ])
    func rejectsCanonicalAliasesUnlessBytesAreCompared(_ json: String) throws {
        let data = Data(json.utf8)
        #expect(throws: (any Error).self) {
            try StrictJSONDocument.validate(data)
        }
        try StrictJSONDocument.validate(data, rejectCanonicalAliases: false)
    }

    @Test(arguments: [#"{"a":1,"\u0061":2}"#, #"{"é":1,"\u00e9":2}"#], [false, true])
    func rejectsAnEscapedDuplicateInEitherMode(_ json: String, rejectCanonicalAliases: Bool) {
        #expect(throws: (any Error).self) {
            try StrictJSONDocument.validate(Data(json.utf8), rejectCanonicalAliases: rejectCanonicalAliases)
        }
    }

    @Test(arguments: [#"{"name":"é😀"}"#, #"{"name":"\u00e9\uD83D\uDE00"}"#, #"{"\uD83D\uDE00":"\/\"\\é"}"#])
    func acceptsUnicodeStringValues(_ json: String) throws {
        try StrictJSONDocument.validate(Data(json.utf8))
    }

    @Test("Malformed UTF-8 is refused in a value, a member name and outside a string")
    func rejectsMalformedUTF8() {
        for (prefix, suffix) in [(#"{"name":""#, #""}"#), (#"{"name":"\n"#, #""}"#), (#"{""#, #"":1}"#), ("[", "]")] {
            for malformed: [UInt8] in [[0xC0, 0xAF], [0xED, 0xA0, 0x80], [0xF0, 0x9F, 0x98], [0x80], [0xFF]] {
                #expect(throws: StrictJSONDocument.ValidationError.invalidJSON, "\(prefix) \(malformed)") {
                    try StrictJSONDocument.validate(Data(prefix.utf8) + malformed + Data(suffix.utf8))
                }
            }
        }
    }

    @Test(arguments: [#"\uD800"#, #"\uDC00"#, #"\uD83Dx"#, #"\uD83D\n"#, #"\uD83D\u0041"#, #"\uD83D\uD83D"#, #"\u12G4"#, #"\x"#])
    func rejectsMalformedEscapes(_ escape: String) {
        for json in [#"["\#(escape)"]"#, #"{"\#(escape)":1}"#] {
            #expect(throws: StrictJSONDocument.ValidationError.invalidJSON, "\(json)") {
                try StrictJSONDocument.validate(Data(json.utf8))
            }
        }
    }

    @Test("A slice of a larger buffer is read from its own start")
    func readsASlice() throws {
        let slice = Data(#"xx{"a":"é"}"#.utf8).dropFirst(2)
        try StrictJSONDocument.validate(slice)
        #expect(throws: StrictJSONDocument.ValidationError.duplicateMember("a")) {
            try StrictJSONDocument.validate(Data(#"xx{"a":1,"a":2}"#.utf8).dropFirst(2))
        }
    }

    @Test("A caller can tell a duplicate member from malformed JSON")
    func statesWhyADocumentIsRefused() {
        let refusals: [(String, StrictJSONDocument.ValidationError)] = [
            (#"{"a":1,"\u0061":2}"#, .duplicateMember("a")), (#"{"a":1"#, .invalidJSON), ("1", .scalarRoot), ("\u{FEFF}{}", .byteOrderMark)
        ]
        for (json, reason) in refusals {
            #expect(throws: reason) { try StrictJSONDocument.validate(Data(json.utf8)) }
        }
    }

    @Test
    func fhirResourceValidationStillRejectsCanonicalAliases() throws {
        try FHIRJSONResourcePayload.validate(Data(#"{"resourceType":"Observation","é":1}"#.utf8))
        let bytes = Data(#"{"resourceType":"Observation","é":1,"e\u0301":2}"#.utf8)
        try StrictJSONDocument.validate(bytes, rejectCanonicalAliases: false)
        #expect(throws: FHIRJSONResourcePayload.ValidationError.duplicateObjectKey("e\u{0301}")) {
            try FHIRJSONResourcePayload.validate(bytes)
        }
    }
}
