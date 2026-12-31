//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


package import Foundation
import GroveFHIRContract
import GroveFHIRScheduler


/// Sends the two requests of ``CustomServerBackend/Server`` as HTTP requests with JSON.
///
/// The requests don't leave the process in the tests: `send` passes them to a ``TestServer``.
@available(iOS 18, macOS 15, watchOS 11, *)
package struct HTTPServerClient: CustomServerBackend.Server {
    package struct Request: Sendable {
        package let method: String
        /// The path with the query.
        package let path: String
        package let token: String
        package let body: Data

        package init(method: String, path: String, token: String, body: Data = Data()) {
            self.method = method
            self.path = path
            self.token = token
            self.body = body
        }
    }

    package struct Response: Sendable {
        package let status: Int
        package let body: Data

        package init(status: Int, body: Data = Data()) {
            self.status = status
            self.body = body
        }
    }

    /// The server is there, but can't answer now.
    package struct Unavailable: Error, CustomStringConvertible {
        let status: Int

        package var description: String {
            "The server can't answer now. The status is \(status)."
        }
    }

    private let path: String
    private let token: @Sendable () -> String
    private let send: @Sendable (Request) async throws -> Response

    /// - Parameters:
    ///   - user: The id of the user. It is a part of every path, so a request can't end up with another user if the app passes the wrong token.
    ///   - token: Returns the current token of the user.
    ///   - send: Sends a request.
    package init(user: String, token: @escaping @Sendable () -> String, send: @escaping @Sendable (Request) async throws -> Response) {
        self.path = "/users/\(user)/scheduler/changes"
        self.token = token
        self.send = send
    }

    package func store(_ writes: [CustomServerBackend.Write]) async throws {
        let changes = writes.map { write in
            LosslessJSONValue.object([
                "resource": write.resource,
                "expectedStatuses": .array(write.expectedStatuses.map { .string($0) })
            ])
        }
        let body = LosslessJSONValue.object(["changes": .array(changes)]).canonicalBytes()
        _ = try await answer(to: Request(method: "POST", path: path, token: token(), body: body))
    }

    package func changes(after cursor: String?) async throws -> CustomServerBackend.Page {
        let query = cursor.map { "?after=" + ($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") } ?? ""
        let answer = try LosslessJSONValue(parsing: await answer(to: Request(method: "GET", path: path + query, token: token())))
        guard case .array(let resources) = answer["resources"], case .string(let cursor) = answer["cursor"],
              case .boolean(let hasMore) = answer["hasMore"] else {
            throw CocoaError(.coderInvalidValue)
        }
        return CustomServerBackend.Page(resources: resources, cursor: cursor, hasMore: hasMore)
    }

    /// Sends a request.
    ///
    /// - Returns: The content of the answer, if the server has done what it was asked to do.
    private func answer(to request: Request) async throws -> Data {
        let response = try await send(request)
        func reason() -> String {
            guard let answer = try? LosslessJSONValue(parsing: response.body), case .string(let reason) = answer["reason"] else {
                return "The server has answered with the status \(response.status)."
            }
            return reason
        }
        switch response.status {
        case 200: return response.body
        case 400, 409, 413, 422: throw CustomServerBackend.Failure.refused(reason: reason())
        case 401, 403: throw CustomServerBackend.Failure.notAllowed(reason: reason())
        case 410: throw CustomServerBackend.Failure.unknownCursor
        // The server can be overloaded, for example. The same request can work later.
        default: throw Unavailable(status: response.status)
        }
    }
}
