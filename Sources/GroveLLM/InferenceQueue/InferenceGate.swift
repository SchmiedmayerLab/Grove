//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

package import Foundation
#if os(iOS) || os(visionOS)
import UIKit
#endif


/// Holds back the steps of an on-device inference while the app is not active.
///
/// The system rejects GPU work of apps in the background, which ends the process. An inference consists of many short steps,
/// such as one per token. It surrounds each step with ``enter()`` and ``leave()`` and therefore stops between two steps
/// and continues at the same position, without losing its progress.
///
/// - Important: ``enter()`` blocks the calling thread. The inference must not run on the main thread.
@available(iOS 18, macOS 15, watchOS 11, *)
package final class InferenceGate: Sendable {
    private let condition = NSCondition()
    /// Waits for the work that a step scheduled but did not wait for.
    private let finishScheduledWork: @Sendable () -> Void
    // Both properties are only accessed while `condition` is locked.
    nonisolated(unsafe) private var isOpen = true
    nonisolated(unsafe) private var isInStep = false
    @MainActor private var observers: [any NSObjectProtocol] = []
    
    
    /// - Parameter finishScheduledWork: Waits for the work that a step scheduled but did not wait for. Called on the thread of the step.
    package init(finishScheduledWork: @escaping @Sendable () -> Void) {
        self.finishScheduledWork = finishScheduledWork
    }
    
    
    /// Begins a step and waits until the gate is open.
    package func enter() {
        condition.withLock {
            while !isOpen {
                condition.wait()
            }
            isInStep = true
        }
    }
    
    /// Ends a step. If the gate closed in the meantime, the scheduled work is finished first.
    package func leave() {
        if condition.withLock({ !isOpen }) {
            finishScheduledWork()
        }
        condition.withLock {
            isInStep = false
            condition.broadcast()
        }
    }
    
    package func open() {
        condition.withLock {
            isOpen = true
            condition.broadcast()
        }
    }
    
    /// Prevents further steps. A step that already began continues.
    package func close() {
        condition.withLock {
            isOpen = false
        }
    }
    
    /// Waits until the current step ended.
    /// - Returns: `false` if the step did not end before the deadline.
    @discardableResult
    package func waitForCurrentStep(until deadline: Date) -> Bool {
        condition.withLock {
            while isInStep {
                guard condition.wait(until: deadline) else {
                    return !isInStep
                }
            }
            return true
        }
    }
    
    /// Closes the gate whenever the app becomes inactive, and opens it once the app is active again.
    ///
    /// - Parameter onChange: Called with `true` when the gate closes and with `false` when it opens.
    @MainActor
    package func followAppActivity(onChange: @escaping @MainActor @Sendable (_ isPaused: Bool) -> Void) {
#if os(iOS) || os(visionOS)
        let pause: @MainActor @Sendable () -> Void = { [weak self] in
            self?.close()
            onChange(true)
        }
        observe(UIApplication.willResignActiveNotification, handler: pause)
        observe(UIApplication.didEnterBackgroundNotification) { [weak self] in
            // The system allows GPU work until this handler returns, and ends apps that block it for several seconds.
            self?.waitForCurrentStep(until: .now.addingTimeInterval(3))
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
    
#if os(iOS) || os(visionOS)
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
