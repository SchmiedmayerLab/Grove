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
            /// How many of 100 requests get lost, how many of the answers, and how many of the answers about something that was stored.
            var losses = (requests: 0, answers: 0, confirmations: 0)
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

        /// Loses some of the requests and answers from now on.
        package func lose(requests: Int = 0, answers: Int = 0, confirmations: Int = 0, seed: UInt64 = 0) {
            state.withLock { state in
                state.losses = (requests, answers, confirmations)
                state.random = SeededGenerator(seed: seed)
            }
        }

        /// Sends requests for a user over this connection.
        package func client(for user: String = "x") -> HTTPServerClient {
            HTTPServerClient(user: user) {
                self.token
            } send: { request in
                let (losesRequest, losesAnswer) = self.state.withLock { state in
                    let losses = max(state.losses.answers, request.method == "POST" ? state.losses.confirmations : 0)
                    return (
                        !state.isOnline || Int.random(in: 0..<100, using: &state.random) < state.losses.requests,
                        Int.random(in: 0..<100, using: &state.random) < losses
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
