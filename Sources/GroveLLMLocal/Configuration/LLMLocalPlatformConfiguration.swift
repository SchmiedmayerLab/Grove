//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2022 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import Foundation

/// Represents the configuration of the Grove ``LLMLocalPlatform``.
@available(iOS 18, macOS 15, watchOS 11, *)
public struct LLMLocalPlatformConfiguration: Sendable {
    /// Represents the memory limit for the MLX GPU.
    public struct MemoryLimit: Sendable {
        // periphery:ignore - read only from physical-device builds (the scan indexes a simulator destination)
        /// The memory limit in MB.
        ///
        /// Allocations wait for scheduled tasks if the limit is exceeded.
        ///
        /// The memory limit defaults to 1.5 times the maximum recommended working set
        /// size reported by the device ([recommendedMaxWorkingSetSize](https://developer.apple.com/documentation/metal/mtldevice/2369280-recommendedmaxworkingsetsize))
        let limit: Int
        
        /// Creates the `MemoryLimit` which configures the GPU used by MLX.
        ///
        /// - Parameters:
        ///   - limit: The memory limit in MB.
        public init(limit: Int) {
            self.limit = limit
        }
    }
    
    /// The cache limit in MB, to disable set limit to `0`.
    public let cacheLimit: Int?
    /// The memory limit for the GPU used by MLX.
    public let memoryLimit: MemoryLimit?
    /// The task priority of the initiated LLM inference tasks.
    public let taskPriority: TaskPriority
    
    
    /// Creates the ``LLMLocalPlatformConfiguration`` which configures the Grove ``LLMLocalPlatform``.
    ///
    /// - Parameters:
    ///   - cacheLimit: The cache limit for the GPU used by MLX, defaults to `nil`.
    ///   - memoryLimit: The memory limit for the GPU used by MLX, defaults to `nil`.
    ///   - taskPriority: The task priority of the initiated LLM inference tasks, defaults to `.userInitiated`.
    public init(
        cacheLimit: Int? = nil,
        memoryLimit: MemoryLimit? = nil,
        taskPriority: TaskPriority = .userInitiated
    ) {
        self.cacheLimit = cacheLimit
        self.memoryLimit = memoryLimit
        self.taskPriority = taskPriority
    }
}
