//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation
import GroveLLM
import Synchronization
import Testing


@Suite("Inference Gate")
struct InferenceGateTests {
    @available(iOS 18, macOS 15, watchOS 11, *)
    private final class Worker: Sendable {
        let steps = Atomic(0)
        let finishedWork = Atomic(0)
        
        /// Performs steps on a separate thread, like the generation of tokens.
        func run(steps count: Int, gate: InferenceGate) async {
            await withCheckedContinuation { continuation in
                Thread.detachNewThread {
                    for _ in 0..<count {
                        gate.checkpoint()
                        Thread.sleep(forTimeInterval: 0.002)
                        self.steps.add(1, ordering: .sequentiallyConsistent)
                    }
                    gate.finish()
                    continuation.resume()
                }
            }
        }
    }
    
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test("No step runs while the gate is closed, and all steps run once it is open again", .timeLimit(.minutes(1)))
    func pausesBetweenSteps() async throws {
        let worker = Worker()
        let gate = InferenceGate { worker.finishedWork.add(1, ordering: .sequentiallyConsistent) }
        async let run: Void = worker.run(steps: 200, gate: gate)
        while worker.steps.load(ordering: .sequentiallyConsistent) < 5 {
            try await Task.sleep(for: .milliseconds(1))
        }
        
        gate.close()
        #expect(gate.waitUntilStopped(before: .now.addingTimeInterval(10)))
        let stepsWhenPaused = worker.steps.load(ordering: .sequentiallyConsistent)
        #expect(stepsWhenPaused < 200)
        try await Task.sleep(for: .milliseconds(100))
        #expect(worker.steps.load(ordering: .sequentiallyConsistent) == stepsWhenPaused)
        #expect(worker.finishedWork.load(ordering: .sequentiallyConsistent) == 1)
        
        gate.open()
        await run
        #expect(worker.steps.load(ordering: .sequentiallyConsistent) == 200)
    }
    
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test("The gate counts as stopped only after the scheduled work is finished", .timeLimit(.minutes(1)))
    func finishesScheduledWork() async {
        let worker = Worker()
        let gate = InferenceGate { worker.finishedWork.add(1, ordering: .sequentiallyConsistent) }
        gate.checkpoint()
        // The gate closes after a step scheduled its work and before the next step begins.
        gate.close()
        #expect(!gate.waitUntilStopped(before: .now.addingTimeInterval(0.05)))
        async let run: Void = worker.run(steps: 1, gate: gate)
        #expect(gate.waitUntilStopped(before: .now.addingTimeInterval(10)))
        #expect(worker.finishedWork.load(ordering: .sequentiallyConsistent) == 1)
        #expect(worker.steps.load(ordering: .sequentiallyConsistent) == 0)
        gate.open()
        await run
        #expect(worker.steps.load(ordering: .sequentiallyConsistent) == 1)
        #expect(gate.wasInterrupted)
    }
    
    @available(iOS 18, macOS 15, watchOS 11, *)
    @Test("An inference that begins while the gate is closed waits without scheduled work", .timeLimit(.minutes(1)))
    func beginsWhileClosed() async throws {
        let worker = Worker()
        let gate = InferenceGate { worker.finishedWork.add(1, ordering: .sequentiallyConsistent) }
        gate.close()
        async let run: Void = worker.run(steps: 1, gate: gate)
        try await Task.sleep(for: .milliseconds(100))
        #expect(worker.steps.load(ordering: .sequentiallyConsistent) == 0)
        gate.open()
        await run
        #expect(worker.steps.load(ordering: .sequentiallyConsistent) == 1)
        #expect(worker.finishedWork.load(ordering: .sequentiallyConsistent) == 0)
    }
}
