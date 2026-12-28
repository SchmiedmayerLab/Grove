//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import FirebaseCore
import Foundation
import Testing


/// The Firestore emulator, with the security rules in `Tests/GroveFirebaseTests/UITests/firestore.rules`.
///
/// `Scripts/run-package-tests.sh GroveFirebase iOS` starts it. Without it, the tests that need it are skipped.
enum FirestoreEmulator {
    static let host = ProcessInfo.processInfo.environment["FIRESTORE_EMULATOR_HOST"]
    private static let project = "grovefirebaseuitests"

    static var isRunning: Bool {
        host != nil
    }

    static func options() -> FirebaseOptions {
        let options = FirebaseOptions(googleAppID: "1:123456789012:ios:1234567890abcdef", gcmSenderID: "123456789012")
        options.projectID = project
        options.apiKey = "A" + String(repeating: "0", count: 38)
        return options
    }

    /// Stores a document as a server does, which the security rules don't apply to.
    ///
    /// - Parameter fields: The fields in the form of Firestore's REST API, or `nil` to delete the document.
    static func write(_ fields: String?, to path: String) async throws {
        try #require(try await send(fields == nil ? "DELETE" : "PATCH", fields: fields, to: path, token: "owner") == 200)
    }

    /// Sends a request as a user who is signed in, or as nobody.
    ///
    /// - Returns: The status code of the response.
    static func send(_ method: String, fields: String? = nil, to path: String, as user: String?) async throws -> Int {
        // The emulator accepts tokens that aren't signed.
        let token = user.map { user in
            [#"{"alg": "none"}"#, #"{"sub": "\#(user)", "user_id": "\#(user)", "aud": "\#(project)", "iss": "https://securetoken.google.com/\#(project)"}"#]
                .map { Data($0.utf8).base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
                .joined(separator: ".") + "."
        }
        return try await send(method, fields: fields, to: path, token: token)
    }

    private static func send(_ method: String, fields: String?, to path: String, token: String?) async throws -> Int {
        let url = try #require(URL(string: "http://\(host ?? "")/v1/projects/\(project)/databases/(default)/documents/\(path)"))
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(token.map { "Bearer \($0)" }, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = fields.map { Data(#"{"fields": \#($0)}"#.utf8) }
        let (_, response) = try await URLSession.shared.data(for: request)
        return try #require(response as? HTTPURLResponse).statusCode
    }
}
