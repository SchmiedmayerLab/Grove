//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2024 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FHIRPathRuntime
import Foundation
import Testing


@Suite
struct StaticExpressionPlanTests {
    // Exact format-2 plans for inherited R4 invariants from guide 9979c5e1.
    // Loading the archived plans requires only the runtime target.
    private static func check(_ encoded: String, digest: String, valid: String, invalid: String) throws {
        let bytes = try #require(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
        let plan = try FHIRPathExpressionPlan.decodeVerified(bytes, expectedSHA256: digest, allowedConstants: [])
        #expect(try plan.encoded() == bytes)
        let clock = FHIRPathClock(instant: Date(timeIntervalSince1970: 1_700_000_000), timeZone: try #require(TimeZone(secondsFromGMT: 0)))
        for (json, expected) in [(valid, true), (invalid, false)] {
            let focus = try FHIRPathNode(jsonData: Data(json.utf8))
            let context = FHIRPathEvaluationContext(focus: [.object(focus)], clock: clock)
            #expect(try plan.evaluate(context: context) == [.boolean(expected)])
        }
        #expect(throws: FHIRPathEvaluationError.self) {
            try FHIRPathExpressionPlan.decodeVerified(bytes, expectedSHA256: String(repeating: "0", count: 64), allowedConstants: [])
        }
    }

    @Test
    func elementHasValueOrChildren() throws {
        // hasValue() or (children().count() > id.count())
        try Self.check(
            """
            eyJyb290Ijp7ImJpbmFyeSI6eyJsaHMiOnsiaW52b2NhdGlvbiI6eyJvcGVyYXRpb24iOnsiZnVuY3Rpb24iOnsiYXJndW1lbnRz
            IjpbXSwiYmFyZUlkZW50aWZpZXIiOnRydWUsIm5hbWUiOiJoYXNWYWx1ZSJ9fX19LCJvcGVyYXRpb24iOiJvciIsInJocyI6eyJw
            YXJlbnRoZXNpemVkIjp7Il8wIjp7ImJpbmFyeSI6eyJsaHMiOnsiaW52b2NhdGlvbiI6eyJvcGVyYXRpb24iOnsiZnVuY3Rpb24i
            OnsiYXJndW1lbnRzIjpbXSwiYmFyZUlkZW50aWZpZXIiOnRydWUsIm5hbWUiOiJjb3VudCJ9fSwicmVjZWl2ZXIiOnsiaW52b2Nh
            dGlvbiI6eyJvcGVyYXRpb24iOnsiZnVuY3Rpb24iOnsiYXJndW1lbnRzIjpbXSwiYmFyZUlkZW50aWZpZXIiOnRydWUsIm5hbWUi
            OiJjaGlsZHJlbiJ9fX19fX0sIm9wZXJhdGlvbiI6Ij4iLCJyaHMiOnsiaW52b2NhdGlvbiI6eyJvcGVyYXRpb24iOnsiZnVuY3Rp
            b24iOnsiYXJndW1lbnRzIjpbXSwiYmFyZUlkZW50aWZpZXIiOnRydWUsIm5hbWUiOiJjb3VudCJ9fSwicmVjZWl2ZXIiOnsiaW52
            b2NhdGlvbiI6eyJvcGVyYXRpb24iOnsibWVtYmVyIjp7Il8wIjoiaWQifX19fX19fX19fX19LCJ2ZXJzaW9uIjoyfQ==
            """,
            digest: "860a226f1e03ee25535193004d968e0a5b9ec2d7b7d977a3c06153978fefa34a",
            valid: #"{"extension":[{"url":"x","valueString":"y"}]}"#,
            invalid: #"{"id":"x"}"#
        )
    }

    @Test
    func extensionValueOrNestedExtensions() throws {
        // extension.exists() != value.exists()
        try Self.check(
            """
            eyJyb290Ijp7ImJpbmFyeSI6eyJsaHMiOnsiaW52b2NhdGlvbiI6eyJvcGVyYXRpb24iOnsiZnVuY3Rpb24iOnsiYXJndW1lbnRz
            IjpbXSwiYmFyZUlkZW50aWZpZXIiOnRydWUsIm5hbWUiOiJleGlzdHMifX0sInJlY2VpdmVyIjp7Imludm9jYXRpb24iOnsib3Bl
            cmF0aW9uIjp7Im1lbWJlciI6eyJfMCI6ImV4dGVuc2lvbiJ9fX19fX0sIm9wZXJhdGlvbiI6IiE9IiwicmhzIjp7Imludm9jYXRp
            b24iOnsib3BlcmF0aW9uIjp7ImZ1bmN0aW9uIjp7ImFyZ3VtZW50cyI6W10sImJhcmVJZGVudGlmaWVyIjp0cnVlLCJuYW1lIjoi
            ZXhpc3RzIn19LCJyZWNlaXZlciI6eyJpbnZvY2F0aW9uIjp7Im9wZXJhdGlvbiI6eyJtZW1iZXIiOnsiXzAiOiJ2YWx1ZSJ9fX19
            fX19fSwidmVyc2lvbiI6Mn0=
            """,
            digest: "1aa0257c9c805801aa92d684a5656da2e4fdfb2dd400d2bbb923ed766eb0c924",
            valid: #"{"url":"x","valueString":"y"}"#,
            invalid: #"{"url":"x","valueString":"y","extension":[{"url":"z"}]}"#
        )
    }

    @Test
    func observationRange() throws {
        // low.exists() or high.exists() or text.exists()
        try Self.check(
            """
            eyJyb290Ijp7ImJpbmFyeSI6eyJsaHMiOnsiYmluYXJ5Ijp7ImxocyI6eyJpbnZvY2F0aW9uIjp7Im9wZXJhdGlvbiI6eyJmdW5j
            dGlvbiI6eyJhcmd1bWVudHMiOltdLCJiYXJlSWRlbnRpZmllciI6dHJ1ZSwibmFtZSI6ImV4aXN0cyJ9fSwicmVjZWl2ZXIiOnsi
            aW52b2NhdGlvbiI6eyJvcGVyYXRpb24iOnsibWVtYmVyIjp7Il8wIjoibG93In19fX19fSwib3BlcmF0aW9uIjoib3IiLCJyaHMi
            OnsiaW52b2NhdGlvbiI6eyJvcGVyYXRpb24iOnsiZnVuY3Rpb24iOnsiYXJndW1lbnRzIjpbXSwiYmFyZUlkZW50aWZpZXIiOnRy
            dWUsIm5hbWUiOiJleGlzdHMifX0sInJlY2VpdmVyIjp7Imludm9jYXRpb24iOnsib3BlcmF0aW9uIjp7Im1lbWJlciI6eyJfMCI6
            ImhpZ2gifX19fX19fX0sIm9wZXJhdGlvbiI6Im9yIiwicmhzIjp7Imludm9jYXRpb24iOnsib3BlcmF0aW9uIjp7ImZ1bmN0aW9u
            Ijp7ImFyZ3VtZW50cyI6W10sImJhcmVJZGVudGlmaWVyIjp0cnVlLCJuYW1lIjoiZXhpc3RzIn19LCJyZWNlaXZlciI6eyJpbnZv
            Y2F0aW9uIjp7Im9wZXJhdGlvbiI6eyJtZW1iZXIiOnsiXzAiOiJ0ZXh0In19fX19fX19LCJ2ZXJzaW9uIjoyfQ==
            """,
            digest: "2670b0f6c7a82205f0b0fe6ce91914870ea6db03282a0cfe67eafac35cbfb826",
            valid: #"{"low":{"value":1}}"#,
            invalid: #"{"type":{"text":"normal"}}"#
        )
    }

    @Test
    func observationAbsentReason() throws {
        // dataAbsentReason.empty() or value.empty()
        try Self.check(
            """
            eyJyb290Ijp7ImJpbmFyeSI6eyJsaHMiOnsiaW52b2NhdGlvbiI6eyJvcGVyYXRpb24iOnsiZnVuY3Rpb24iOnsiYXJndW1lbnRz
            IjpbXSwiYmFyZUlkZW50aWZpZXIiOnRydWUsIm5hbWUiOiJlbXB0eSJ9fSwicmVjZWl2ZXIiOnsiaW52b2NhdGlvbiI6eyJvcGVy
            YXRpb24iOnsibWVtYmVyIjp7Il8wIjoiZGF0YUFic2VudFJlYXNvbiJ9fX19fX0sIm9wZXJhdGlvbiI6Im9yIiwicmhzIjp7Imlu
            dm9jYXRpb24iOnsib3BlcmF0aW9uIjp7ImZ1bmN0aW9uIjp7ImFyZ3VtZW50cyI6W10sImJhcmVJZGVudGlmaWVyIjp0cnVlLCJu
            YW1lIjoiZW1wdHkifX0sInJlY2VpdmVyIjp7Imludm9jYXRpb24iOnsib3BlcmF0aW9uIjp7Im1lbWJlciI6eyJfMCI6InZhbHVl
            In19fX19fX19LCJ2ZXJzaW9uIjoyfQ==
            """,
            digest: "9505690b7f7b64a08233949472cf6b1c777c9ace3411aedc33517ca8019745f0",
            valid: #"{"resourceType":"Observation","valueQuantity":{"value":72}}"#,
            invalid: #"{"resourceType":"Observation","valueQuantity":{"value":72},"dataAbsentReason":{"text":"absent"}}"#
        )
    }
}
