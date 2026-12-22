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

    @Test("A caller can tell a duplicate member from malformed JSON")
    func statesWhyADocumentIsRefused() {
        let refusals: [(String, StrictJSONDocument.ValidationError)] = [
            (#"{"a":1,"\u0061":2}"#, .duplicateMember("a")), (#"{"a":1"#, .invalidJSON), ("1", .scalarRoot), ("\u{FEFF}{}", .byteOrderMark)
        ]
        for (json, reason) in refusals {
            #expect(throws: reason) { try StrictJSONDocument.validate(Data(json.utf8)) }
        }
    }

    @Test(arguments: [#"{"name":"é😀"}"#, #"{"name":"\u00e9\uD83D\uDE00"}"#])
    func acceptsUnicodeStringValues(_ json: String) throws {
        try StrictJSONDocument.validate(Data(json.utf8))
    }

    @Test
    func rejectsMalformedUTF8AndSurrogateEscapes() {
        let malformedUTF8 = Data(Array(#"{"name":""#.utf8) + [0xC0, 0xAF] + Array(#""}"#.utf8))
        #expect(throws: (any Error).self) {
            try StrictJSONDocument.validate(malformedUTF8)
        }
        #expect(throws: (any Error).self) {
            try StrictJSONDocument.validate(Data(#"{"name":"\uD800"}"#.utf8))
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
