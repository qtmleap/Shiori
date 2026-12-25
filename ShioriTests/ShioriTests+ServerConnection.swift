@testable import Shiori
import ShioriCore
import XCTest

@MainActor
extension ShioriTests {
    func testQuickConnectApprovalSignsInAndCompletesOnce() async throws {
        let harness = ConnectionHarness()
        await harness.connect()
        XCTAssertEqual(harness.model.serverURLInput, "https://media.example", "A public host defaults to TLS")
        XCTAssertEqual(harness.model.quickConnectCode, "000001")
        XCTAssertTrue(harness.model.isPolling)
        XCTAssertFalse(harness.model.isLoading)

        try await harness.pollIsWaiting()
        await harness.clock.tick()
        try await harness.pollIsWaiting()
        XCTAssertEqual(harness.server.checks, ["secret1"])
        XCTAssertEqual(harness.completions, 0, "Not approved yet")

        harness.server.approved = ["secret1"]
        let poll = try XCTUnwrap(harness.model.pollingTask)
        await harness.clock.tick()
        await poll.value
        XCTAssertEqual(harness.server.authenticated, ["secret1"])
        XCTAssertEqual(harness.server.jellyfin.accessToken, "token-secret1")
        XCTAssertEqual(harness.syncs, 1)
        XCTAssertEqual(harness.completions, 1)
        XCTAssertFalse(harness.model.isPolling)
        XCTAssertNil(harness.model.errorMessage)

        harness.model.authMethod = .password
        harness.model.username = "reader"
        await harness.model.loginWithPassword(using: harness.services)
        XCTAssertEqual(harness.completions, 1, "The screen reports success only once")
    }

    func testQuickConnectTimesOutAfterFourMinutesOfPolling() async throws {
        let harness = ConnectionHarness()
        await harness.connect()
        let poll = try XCTUnwrap(harness.model.pollingTask)
        for _ in 0 ..< ServerConnectionModel.pollLimit {
            try await harness.pollIsWaiting()
            await harness.clock.tick()
        }
        await poll.value

        XCTAssertEqual(harness.server.checks.count, 120)
        let intervals = await harness.clock.requested
        XCTAssertEqual(intervals.reduce(.zero, +), .seconds(240))
        XCTAssertFalse(harness.model.isPolling)
        XCTAssertEqual(harness.model.errorMessage, String(localized: "タイムアウトしました。再発行してください。"))
        XCTAssertEqual(harness.completions, 0)
    }

    func testReissuedCodeSupersedesTheOldPoll() async throws {
        let harness = ConnectionHarness()
        await harness.connect()
        try await harness.pollIsWaiting()
        let old = try XCTUnwrap(harness.model.pollingTask)

        await harness.connect()
        await old.value
        XCTAssertEqual(harness.model.quickConnectCode, "000002")
        XCTAssertNil(harness.model.errorMessage, "Superseding is not a timeout")
        XCTAssertTrue(harness.model.isPolling)

        harness.server.approved = ["secret1", "secret2"]
        try await harness.pollIsWaiting()
        let poll = try XCTUnwrap(harness.model.pollingTask)
        await harness.clock.tick()
        await poll.value
        XCTAssertEqual(harness.server.checks, ["secret2"], "The replaced code is never checked again")
        XCTAssertEqual(harness.server.authenticated, ["secret2"])
        XCTAssertEqual(harness.completions, 1)
    }

    func testDismissStopsPollingImmediately() async throws {
        let harness = ConnectionHarness()
        await harness.connect()
        try await harness.pollIsWaiting()
        let poll = try XCTUnwrap(harness.model.pollingTask)
        harness.server.approved = ["secret1"]

        harness.model.stopPolling()
        await poll.value
        await harness.clock.tick()

        XCTAssertNil(harness.model.pollingTask)
        XCTAssertFalse(harness.model.isPolling)
        XCTAssertNil(harness.model.errorMessage)
        XCTAssertEqual(harness.server.checks, [])
        XCTAssertEqual(harness.server.authenticated, [])
        XCTAssertEqual(harness.completions, 0)
    }

    func testDismissWhileTheCodeIsBeingIssuedNeverStartsPolling() async throws {
        let harness = ConnectionHarness()
        harness.server.holdsInitiation = true
        let connecting = Task { await harness.connect() }
        try await waitUntil("initiation") { harness.server.initiations == 1 }
        XCTAssertTrue(harness.model.isLoading)

        harness.model.stopPolling()
        XCTAssertFalse(harness.model.isLoading)
        harness.server.holdsInitiation = false
        await connecting.value

        XCTAssertNil(harness.model.pollingTask, "A request that outlives the screen must not respawn the poll")
        XCTAssertNil(harness.model.quickConnectCode)
        XCTAssertFalse(harness.model.isPolling)
        let sleeping = await harness.clock.sleeping
        XCTAssertEqual(sleeping, 0)
    }

    func testSwitchingToPasswordStopsPollingAndSignsInOnce() async throws {
        let harness = ConnectionHarness()
        await harness.connect()
        try await harness.pollIsWaiting()
        let poll = try XCTUnwrap(harness.model.pollingTask)

        harness.model.authMethod = .password
        harness.model.authMethodDidChange()
        await poll.value
        XCTAssertFalse(harness.model.isPolling)
        XCTAssertFalse(harness.model.canSubmit, "A user name is required")

        harness.model.username = " reader "
        XCTAssertTrue(harness.model.canSubmit)
        harness.server.passwordError = JellyfinError.httpError(statusCode: 401, message: nil)
        await harness.model.loginWithPassword(using: harness.services)
        XCTAssertNotNil(harness.model.errorMessage)
        XCTAssertFalse(harness.model.isLoading)
        XCTAssertEqual(harness.completions, 0)

        harness.server.passwordError = nil
        await harness.model.loginWithPassword(using: harness.services)
        XCTAssertNil(harness.model.errorMessage)
        XCTAssertEqual(harness.server.authenticated, ["reader"])
        XCTAssertEqual(harness.server.installed, ["reader"])
        XCTAssertEqual(harness.server.jellyfin.session?.username, "reader")
        XCTAssertEqual(harness.server.jellyfin.accessToken, "token-reader")
        XCTAssertEqual(harness.completions, 1)
    }

    func testAbandonedAuthenticationNeverSyncsOrCompletes() async throws {
        for method in ServerConnectionModel.AuthMethod.allCases {
            for dismisses in [true, false] {
                let harness = ConnectionHarness()
                harness.server.authentication.holdNext()
                let signIn = try await harness.signIn(method)
                try await waitUntil("authentication") { harness.server.authentication.isHolding }

                if dismisses {
                    harness.model.dismiss()
                } else {
                    harness.model.authMethod = method == .password ? .quickConnect : .password
                    harness.model.authMethodDidChange()
                }
                harness.server.authentication.release()
                await signIn.value

                XCTAssertEqual(harness.server.installed, [], "\(method) dismisses: \(dismisses)")
                XCTAssertNil(harness.server.jellyfin.session, "\(method) dismisses: \(dismisses)")
                XCTAssertNil(harness.server.jellyfin.accessToken, "\(method) dismisses: \(dismisses)")
                XCTAssertEqual(harness.syncs, 0, "\(method) dismisses: \(dismisses)")
                XCTAssertEqual(harness.completions, 0, "\(method) dismisses: \(dismisses)")
                XCTAssertNil(harness.model.errorMessage)
                XCTAssertFalse(harness.model.isLoading)
                XCTAssertFalse(harness.model.isPolling)
            }
        }
    }

    func testAbandonedPasswordLoginLeavesTheInstalledSessionAlone() async throws {
        for cancelsTask in [true, false] {
            let harness = ConnectionHarness()
            let first = try await harness.signIn(.password, username: "first")
            await first.value
            let epoch = harness.server.jellyfin.sessionEpoch

            harness.server.authentication.holdNext()
            // A new screen: this one already reported success.
            let second = try await harness.signIn(.password, username: "second")
            try await waitUntil("second login") { harness.server.authentication.isHolding }
            XCTAssertEqual(harness.server.jellyfin.session?.username, "first", "Checking a password signs nobody in")

            if cancelsTask {
                second.cancel()
            } else {
                harness.model.dismiss()
            }
            harness.server.authentication.release()
            await second.value

            XCTAssertEqual(harness.server.installed, ["first"], "cancels: \(cancelsTask)")
            XCTAssertEqual(harness.server.jellyfin.session?.username, "first")
            XCTAssertEqual(harness.server.jellyfin.accessToken, "token-first")
            XCTAssertEqual(harness.server.jellyfin.sessionEpoch, epoch)
            XCTAssertEqual(harness.syncs, 1)
            XCTAssertFalse(harness.model.isLoading)
        }
    }

    func testDismissDuringLibrarySyncNeverCompletesOrRestarts() async throws {
        for method in ServerConnectionModel.AuthMethod.allCases {
            let harness = ConnectionHarness()
            harness.librarySync.holdNext()
            let signIn = try await harness.signIn(method)
            try await waitUntil("library sync") { harness.librarySync.isHolding }

            harness.model.dismiss()
            harness.librarySync.release()
            await signIn.value
            XCTAssertEqual(harness.completions, 0, "\(method)")

            let initiations = harness.server.initiations
            await harness.connect()
            await harness.model.loginWithPassword(using: harness.services)
            XCTAssertEqual(harness.server.initiations, initiations, "A late tap starts nothing")
            XCTAssertEqual(harness.syncs, 1)
            XCTAssertEqual(harness.completions, 0)
            XCTAssertNil(harness.model.pollingTask)
        }
    }

    func testReissueIgnoresTheOldCodeStillSigningIn() async throws {
        for duringSync in [false, true] {
            let harness = ConnectionHarness()
            let gate = duringSync ? harness.librarySync : harness.server.authentication
            gate.holdNext()
            let old = try await harness.signIn(.quickConnect)
            try await waitUntil("old code") { gate.isHolding }

            await harness.connect()
            try await harness.pollIsWaiting()
            gate.release()
            await old.value

            XCTAssertEqual(harness.model.quickConnectCode, "000002")
            XCTAssertTrue(harness.model.isPolling, "The new code is still awaiting approval")
            XCTAssertNotNil(harness.model.pollingTask)
            XCTAssertEqual(harness.server.installed, duringSync ? ["secret1"] : [], "A replaced code never signs in")
            XCTAssertEqual(harness.syncs, duringSync ? 1 : 0)
            XCTAssertEqual(harness.completions, 0)
            harness.model.dismiss()
        }
    }

    func testSupersededPasswordLoginLeavesTheNewOneAlone() async throws {
        let failure = JellyfinError.httpError(statusCode: 401, message: nil)
        for oldError in [failure, nil] {
            let harness = ConnectionHarness()
            harness.server.passwordError = oldError
            harness.server.authentication.holdNext()
            let old = try await harness.signIn(.password, username: "old")
            try await waitUntil("old login") { harness.server.authentication.isHolding }
            XCTAssertNil(harness.server.jellyfin.session)

            harness.server.passwordError = nil
            harness.librarySync.holdNext()
            let new = try await harness.signIn(.password, username: "new")
            try await waitUntil("new login") { harness.librarySync.isHolding }
            harness.server.authentication.release()
            await old.value

            XCTAssertEqual(harness.server.installed, ["new"], "The superseded answer is never installed")
            XCTAssertEqual(harness.server.jellyfin.session?.username, "new")
            XCTAssertEqual(harness.server.jellyfin.accessToken, "token-new")
            XCTAssertNil(harness.model.errorMessage)
            XCTAssertTrue(harness.model.isLoading, "The new login is still syncing")
            XCTAssertEqual(harness.syncs, 1)
            XCTAssertEqual(harness.completions, 0)

            harness.librarySync.release()
            await new.value
            XCTAssertEqual(harness.completions, 1)
            XCTAssertFalse(harness.model.isLoading)
        }
    }
}
