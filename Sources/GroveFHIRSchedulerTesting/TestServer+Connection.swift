//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//


import GroveFHIRScheduler
import Synchronization


@available(iOS 18, macOS 15, watchOS 11, *)
extension TestServer {
    /// The connection between a device and the server.
    package final class Connection: Sendable {
        package struct Lost: Error {}

        private struct State {
            var isOnline: Bool
            var token = "x"
            var random = SeededGenerator(seed: 0)
            /// How many of 100 requests and answers get lost, and whether this is only for requests with this method.
            var losses = (requests: 0, answers: 0, method: String?.none)
        }

        private let state: Mutex<State>
        private let server: TestServer

        package var isOnline: Bool {
            get { state.withLock { $0.isOnline } }
            set { state.withLock { $0.isOnline = newValue } }
        }

        package var token: String {
            get { state.withLock { $0.token } }
            set { state.withLock { $0.token = newValue } }
        }

        package init(to server: TestServer, isOnline: Bool = true) {
            self.server = server
            self.state = Mutex(State(isOnline: isOnline))
        }

        /// Loses some of 100 requests and answers from now on, or none any more.
        ///
        /// - Parameters:
        ///   - requests: How many requests don't reach the server.
        ///   - answers: How many answers don't reach the device, although the server has done what it was asked to do.
        ///   - method: `POST` for the requests that store something, `GET` for the others, or `nil` for both.
        ///   - seed: Decides which ones get lost.
        package func lose(requests: Int = 0, answers: Int = 0, of method: String? = nil, seed: UInt64 = 0) {
            state.withLock { state in
                state.losses = (requests, answers, method)
                state.random = SeededGenerator(seed: seed)
            }
        }

        /// Sends requests for a user over this connection.
        package func client(for user: String = "x") -> HTTPServerClient {
            HTTPServerClient(user: user) {
                self.token
            } send: { request in
                let (losesRequest, losesAnswer) = self.state.withLock { state in
                    let isMeant = state.losses.method == nil || state.losses.method == request.method
                    return (
                        !state.isOnline || Int.random(in: 0..<100, using: &state.random) < (isMeant ? state.losses.requests : 0),
                        Int.random(in: 0..<100, using: &state.random) < (isMeant ? state.losses.answers : 0)
                    )
                }
                guard !losesRequest else {
                    throw Lost()
                }
                let response = await self.server.respond(to: request)
                guard !losesAnswer else {
                    throw Lost()
                }
                return response
            }
        }
    }
}
