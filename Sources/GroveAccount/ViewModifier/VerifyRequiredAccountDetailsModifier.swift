//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2023 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import GroveLegacyIdentifiers
import SwiftUI


@available(iOS 18, macOS 15, watchOS 11, *)
private struct FollowUpSession: Identifiable {
    var id: String {
        details.userId
    }

    let details: AccountDetails
    let requiredKeys: [any AccountKey.Type]
}


@available(iOS 18, macOS 15, watchOS 11, *)
struct VerifyRequiredAccountDetailsModifier: ViewModifier {
    private struct DetailsState: Equatable {
        // periphery:ignore - read by the synthesized Equatable that drives change detection
        let accountId: String?
        // periphery:ignore - read by the synthesized Equatable that drives change detection
        let signedIn: Bool
        // periphery:ignore - read by the synthesized Equatable that drives change detection
        let isIncomplete: Bool? // swiftlint:disable:this discouraged_optional_boolean
        // periphery:ignore - read by the synthesized Equatable that drives change detection
        let isAnonymous: Bool? // swiftlint:disable:this discouraged_optional_boolean
    }
    private let enabled: Bool

    @Environment(Account.self)
    private var account

    @SceneStorage("org.grovealliance.account.startupAccountCheck")
    private var verifiedAccount = false
    @SceneStorage("org.grovealliance.account.startupAccountCheck.accountId")
    private var verifiedAccountId: String?
    @SceneStorage(LegacySceneStorageKey.accountStartupCheck)
    private var legacyVerifiedAccount: Bool? // swiftlint:disable:this discouraged_optional_boolean

    @State private var followUpSession: FollowUpSession?
    /// Whether the startup window has passed; a later sign-in is the account setup's to complete, not this check's.
    @State private var startupWindowEnded = false

    @MainActor private var checkState: AccountStartupCheckState {
        AccountStartupCheckState(
            verifiedAccount: verifiedAccount,
            verifiedAccountId: verifiedAccountId,
            legacyVerifiedAccount: legacyVerifiedAccount
        )
    }

    @MainActor private var state: DetailsState {
        DetailsState(
            accountId: account.details?.accountId,
            signedIn: account.signedIn,
            isIncomplete: account.details?.isIncomplete,
            isAnonymous: account.details?.isAnonymous
        )
    }

    nonisolated init(enabled: Bool = true) {
        self.enabled = enabled
    }


    func body(content: Content) -> some View {
        content
            .sheet(item: $followUpSession) { session in
                NavigationStack {
                    FollowUpInfoSheet(keys: session.requiredKeys)
                }
            }
            .onChange(of: state, initial: true) {
                guard enabled else {
                    return
                }

                guard let details = account.details, !details.isIncomplete, !details.isAnonymous else {
                    followUpSession = nil
                    return
                }

                guard !startupWindowEnded else {
                    return
                }

                var checkState = self.checkState
                let missingKeys = account.configuration.missingRequiredKeys(for: details)
                let followUpKeys = checkState.evaluate(for: details, missingKeys: missingKeys)
                if !followUpKeys.isEmpty {
                    followUpSession = FollowUpSession(details: details, requiredKeys: followUpKeys)
                }

                syncState(from: checkState)
            }
            .task {
                var checkState = self.checkState
                if checkState.verifiedAccount && checkState.legacyVerifiedAccount != nil {
                    checkState.legacyVerifiedAccount = nil
                    syncState(from: checkState)
                }

                try? await Task.sleep(for: .seconds(5)) // we let the initial account setup take up to 5s
                startupWindowEnded = true
                // The account may have been verified while this task slept.
                checkState = self.checkState
                guard !checkState.verifiedAccount else {
                    return
                }
                checkState.handleStartupTimeout()
                syncState(from: checkState)
            }
    }

    @MainActor
    private func syncState(from checkState: AccountStartupCheckState) {
        if verifiedAccount != checkState.verifiedAccount {
            verifiedAccount = checkState.verifiedAccount
        }
        if verifiedAccountId != checkState.verifiedAccountId {
            verifiedAccountId = checkState.verifiedAccountId
        }
        if legacyVerifiedAccount != checkState.legacyVerifiedAccount {
            legacyVerifiedAccount = checkState.legacyVerifiedAccount
        }
    }
}
