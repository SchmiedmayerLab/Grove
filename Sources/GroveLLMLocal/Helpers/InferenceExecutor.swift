//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if MLX
import Dispatch


// periphery:ignore - used only from physical-device builds (the scan indexes a simulator destination)
/// Runs inference work on its own thread, as it blocks the thread for seconds, or longer while the app is not active.
@available(iOS 18, macOS 15, watchOS 11, *)
final class InferenceExecutor: TaskExecutor {
    private let queue = DispatchQueue(label: "org.grovealliance.GroveLLMLocal.inference", qos: .userInitiated)
    
    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async {
            job.runSynchronously(on: self.asUnownedTaskExecutor())
        }
    }
}
#endif
