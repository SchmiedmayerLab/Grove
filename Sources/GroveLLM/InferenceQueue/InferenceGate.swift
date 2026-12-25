//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
#if (os(iOS) || os(visionOS)) && !targetEnvironment(macCatalyst)
import UIKit
#endif


/// Holds back an on-device inference while the app is not active.
///
/// The system rejects GPU work of apps in the background, which can end the process. An inference consists of many short steps,
/// such as one per token. It calls ``checkpoint()`` before each step and therefore stops between two steps
/// and continues at the same position, without losing its progress.
@available(iOS 18, macOS 15, watchOS 11, *)
package final class InferenceGate: Sendable {
    private let condition = NSCondition()
    private let waitForScheduledWork: @Sendable () -> Void
    // These properties are only accessed while `condition` is locked.
    nonisolated(unsafe) private var isOpen = true
    nonisolated(unsafe) private var isWorking = false
    nonisolated(unsafe) private var hasClosed = false
    @MainActor private var observers: [any NSObjectProtocol] = []
    
    /// Indicates if the gate was closed at any time.
    package var wasInterrupted: Bool {
        condition.withLock { hasClosed }
    }
    
    
    /// - Parameter waitForScheduledWork: Waits for work that earlier steps scheduled. Called on the thread of the inference.
    package init(waitForScheduledWork: @escaping @Sendable () -> Void = {}) {
        self.waitForScheduledWork = waitForScheduledWork
    }
    
    
    /// Marks the beginning of a step. If the gate is closed, finishes the scheduled work and waits until the gate is open.
    ///
    /// - Important: This method blocks the calling thread.
    package func checkpoint() {
        condition.lock()
        defer {
            condition.unlock()
        }
        while !isOpen {
            if isWorking {
                // Unlocked in the meantime, so that the gate can open and `waitUntilStopped(before:)` can reach its deadline.
                condition.unlock()
                waitForScheduledWork()
                condition.lock()
                isWorking = false
                condition.broadcast()
            } else {
                condition.wait()
            }
        }
        isWorking = true
    }
    
    /// Marks the end of the inference, once its scheduled work is finished.
    package func finish() {
        condition.withLock {
            isWorking = false
            condition.broadcast()
        }
    }
    
    package func open() {
        condition.withLock {
            isOpen = true
            condition.broadcast()
        }
    }
    
    /// Stops the inference at its next checkpoint.
    package func close() {
        condition.withLock {
            isOpen = false
            hasClosed = true
        }
    }
    
    /// Waits until the inference stopped at a checkpoint or ended.
    /// - Returns: `false` if this did not happen before the deadline.
    @discardableResult
    package func waitUntilStopped(before deadline: Date) -> Bool {
        condition.withLock {
            while isWorking, condition.wait(until: deadline) {}
            return !isWorking
        }
    }
    
    /// Closes the gate whenever the app becomes inactive, and opens it once the app is active again.
    ///
    /// Has no effect on a Mac, where apps can use the GPU at any time.
    /// - Parameter onChange: Called with `true` when the gate closes and with `false` when it opens.
    @MainActor
    package func followAppActivity(onChange: @escaping @MainActor @Sendable (_ isPaused: Bool) -> Void = { _ in }) {
#if (os(iOS) || os(visionOS)) && !targetEnvironment(macCatalyst)
        guard !ProcessInfo.processInfo.isiOSAppOnMac else {
            return
        }
        let pause: @MainActor @Sendable () -> Void = { [weak self] in
            self?.close()
            onChange(true)
        }
        observe(UIApplication.willResignActiveNotification, handler: pause)
        observe(UIApplication.didEnterBackgroundNotification) { [weak self] in
            self?.close()
            // The system allows GPU work until this handler returns, and ends apps that block it for several seconds.
            self?.waitUntilStopped(before: .now.addingTimeInterval(3))
        }
        observe(UIApplication.didBecomeActiveNotification) { [weak self] in
            self?.open()
            onChange(false)
        }
        if UIApplication.shared.applicationState != .active {
            pause()
        }
#endif
    }
    
#if (os(iOS) || os(visionOS)) && !targetEnvironment(macCatalyst)
    @MainActor
    private func observe(_ name: Notification.Name, handler: @escaping @MainActor @Sendable () -> Void) {
        // Without a queue, the handler runs before the system continues with the transition.
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated(handler)
        })
    }
#endif
    
    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }
}
