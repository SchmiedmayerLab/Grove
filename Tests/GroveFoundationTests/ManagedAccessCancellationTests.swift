//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Schmiedmayer Lab and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

@testable import GroveFoundation
import Testing


@MainActor
@Suite
struct ManagedAccessCancellationTests {
    private enum TestError: Error {
        case cancelled
    }

    @Test(arguments: [false, true])
    func throwingAccessCanBeReusedAfterCancellation(useCustomError: Bool) async throws {
        let access = ManagedAsynchronousAccess<String, any Error>()
        let (started, start) = AsyncStream<Void>.makeStream()
        let timeout = deadline {
            start.finish()
            access.cancelAll()
        }
        defer { timeout.cancel() }

        let active = Task {
            try await access.perform {
                start.yield()
                start.finish()
            }
        }
        for await _ in started {
            break
        }
        #expect(access.ongoingAccess)

        access.cancelAll(error: useCustomError ? TestError.cancelled : nil)
        access.cancelAll()
        #expect(!access.ongoingAccess)

        if useCustomError {
            await #expect(throws: TestError.cancelled) {
                try await active.value
            }
        } else {
            await #expect(throws: CancellationError.self) {
                try await active.value
            }
        }
        #expect(active.isCancelled)

        let value = try await access.perform {
            #expect(access.ongoingAccess)
            #expect(!access.resume(returning: "Reused"))
        }
        #expect(value == "Reused")
        #expect(!access.ongoingAccess)
    }

    @Test
    func nonThrowingContinuationCanBeReusedAfterCancellation() async throws {
        let access = ManagedAsynchronousAccess<Void, Never>()
        let (started, start) = AsyncStream<Void>.makeStream()
        let timeout = deadline {
            start.finish()
            access.cancelAll()
        }
        defer { timeout.cancel() }

        let active = Task {
            try await access.perform {
                start.yield()
                start.finish()
            }
        }
        for await _ in started {
            break
        }
        #expect(access.ongoingAccess)

        access.cancelAll()
        access.cancelAll()
        #expect(!access.ongoingAccess)
        await #expect(throws: CancellationError.self) {
            try await active.value
        }
        #expect(active.isCancelled)

        try await access.perform {
            #expect(access.ongoingAccess)
            #expect(!access.resume())
        }
        #expect(!access.ongoingAccess)
    }

    private func deadline(_ cancel: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task {
            do {
                try await Task.sleep(for: .seconds(5))
            } catch {
                return
            }
            Issue.record("Timed out waiting for managed access")
            cancel()
        }
    }
}
