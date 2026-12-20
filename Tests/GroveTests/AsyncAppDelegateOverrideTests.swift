//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2022 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

#if os(iOS)
import Grove
import Testing
import UIKit


private final class AsyncAppDelegate: GroveAppDelegate {
    override func application(
        _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
    ) async -> UIBackgroundFetchResult {
        .newData
    }
}


@MainActor
struct AsyncAppDelegateOverrideTests {
    @Test
    func existingAsyncOverrideStillOwnsTheUIKitEntry() async {
        let delegate: any UIApplicationDelegate = AsyncAppDelegate()
        let completion = AsyncStream<UIBackgroundFetchResult>.makeStream()
        let invoked: Void? = delegate.application?(UIApplication.shared, didReceiveRemoteNotification: [:]) {
            completion.continuation.yield($0)
            completion.continuation.finish()
        }
        #expect(invoked != nil)
        if invoked == nil { completion.continuation.finish() }
        var results = completion.stream.makeAsyncIterator()
        #expect(await results.next() == .newData)
    }
}
#endif
