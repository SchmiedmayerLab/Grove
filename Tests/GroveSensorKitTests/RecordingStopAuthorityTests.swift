//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2025 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if os(iOS)
@testable import GroveSensorKit
import Testing


@MainActor
struct RecordingStopAuthorityTests {
    @Test
    func finalAuthorityCheckAndCommandShareTheMainActor() async throws {
        let prepared = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        var currentSession = 1
        var issued: [Int] = []

        let stale = Task { @MainActor in
            prepared.continuation.yield(())
            for await _ in resume.stream { break }
            try await issueRecordingStop(checking: {
                MainActor.preconditionIsolated()
                guard currentSession == 1 else { throw CancellationError() }
            }, command: { acknowledgement in
                issued.append(1)
                acknowledgement.resume()
            })
        }
        for await _ in prepared.stream { break }
        currentSession = 2
        resume.continuation.yield(())
        await #expect(throws: CancellationError.self) { try await stale.value }
        #expect(issued.isEmpty)

        var acknowledgedByCaller = false
        let acknowledgements = AsyncStream<CheckedContinuation<Void, any Error>>.makeStream()
        let valid = Task { @MainActor in
            try await issueRecordingStop(checking: {
                MainActor.preconditionIsolated()
                #expect(currentSession == 2)
            }, command: { acknowledgement in
                MainActor.preconditionIsolated()
                issued.append(currentSession)
                acknowledgements.continuation.yield(acknowledgement)
            })
            acknowledgedByCaller = true
        }
        var callbacks = acknowledgements.stream.makeAsyncIterator()
        let acknowledgement = try #require(await callbacks.next())
        #expect(issued == [2])
        #expect(!acknowledgedByCaller)
        acknowledgement.resume()
        try await valid.value
        #expect(acknowledgedByCaller)
    }
}
#endif
