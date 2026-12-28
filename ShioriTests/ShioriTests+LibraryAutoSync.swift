@testable import Shiori
import ShioriCore
import XCTest

@MainActor
private final class AutoSyncProbe {
    var syncs = 0
    var connects = 0
    var externalSyncRunning = false
    /// Results handed out by `sync()` in order; `true` once exhausted.
    var outcomes: [Bool] = []
    var gateOpen = true
    var continuation: AsyncThrowingStream<JellyfinLibraryEvent, Error>.Continuation?

    func events() -> AsyncThrowingStream<JellyfinLibraryEvent, Error> {
        connects += 1
        return AsyncThrowingStream { continuation = $0 }
    }

    func sync() -> Bool {
        syncs += 1
        return outcomes.isEmpty ? true : outcomes.removeFirst()
    }

    /// Holds `sharedFlag` (standing in for the store-wide `isSyncingJellyfin`) until `gateOpen`.
    func gatedSync(sharedFlag: AutoSyncProbe) async -> Bool {
        sharedFlag.externalSyncRunning = true
        while !gateOpen {
            try? await Task.sleep(for: .milliseconds(5))
        }
        sharedFlag.externalSyncRunning = false
        return sync()
    }

    func waitUntil(timeout: TimeInterval = 3, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                return false
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }
}

@MainActor
private func fastPolicy() -> LibraryAutoSyncCoordinator.Policy {
    var policy = LibraryAutoSyncCoordinator.Policy()
    policy.debounce = .milliseconds(60)
    policy.maxDebounce = .milliseconds(250)
    policy.foregroundSettleDelay = .milliseconds(5)
    policy.fallbackPollInterval = .milliseconds(100)
    policy.initialBackoff = .milliseconds(20)
    policy.maxBackoff = .milliseconds(80)
    policy.busyPollInterval = .milliseconds(5)
    policy.busyWaitLimit = .seconds(2)
    return policy
}

@MainActor
private func startAutoSync(
    _ coordinator: LibraryAutoSyncCoordinator,
    sessionID: String = "s",
    probe: AutoSyncProbe,
    shared: AutoSyncProbe? = nil,
) -> Task<Void, Never> {
    let flag = shared ?? probe
    return Task {
        await coordinator.run(
            sessionID: sessionID,
            events: { probe.events() },
            isExternalSyncRunning: { flag.externalSyncRunning },
            sync: { await probe.gatedSync(sharedFlag: flag) },
        )
    }
}

@MainActor
extension ShioriTests {
    func testLibraryEventsWebSocketURLPreservesSubpathAndDropsCredentials() {
        XCTAssertEqual(
            JellyfinLibraryEventsEndpoint
                .webSocketURL(serverURL: "https://u:p@host.example:8920/jelly/?k=x#f")?.absoluteString,
            "wss://host.example:8920/jelly/socket",
        )
        XCTAssertEqual(
            JellyfinLibraryEventsEndpoint.webSocketURL(serverURL: "http://10.0.0.2:8096")?.absoluteString,
            "ws://10.0.0.2:8096/socket",
        )
        XCTAssertNil(JellyfinLibraryEventsEndpoint.webSocketURL(serverURL: "ftp://host"))
    }

    func testJellyfinSocketMessageParsing() {
        XCTAssertEqual(JellyfinSocketMessage.parse(#"{"MessageType":"LibraryChanged","Data":{}}"#), .libraryChanged)
        XCTAssertEqual(
            JellyfinSocketMessage.parse(#"{"MessageType":"ForceKeepAlive","Data":60}"#),
            .forceKeepAlive(timeout: 60),
        )
        XCTAssertEqual(JellyfinSocketMessage.parse(#"{"MessageType":"Sessions","Data":[]}"#), .other)
        XCTAssertEqual(JellyfinSocketMessage.parse("not json"), .other)
        XCTAssertEqual(JellyfinLibraryEventsEndpoint.keepAliveInterval(serverTimeout: 60), 30)
        XCTAssertEqual(JellyfinLibraryEventsEndpoint.keepAliveInterval(serverTimeout: nil), 30)
    }

    func testAutoSyncDebouncesEventBurstAndSkipsSceneBounce() async {
        let probe = AutoSyncProbe()
        let coordinator = LibraryAutoSyncCoordinator(policy: fastPolicy())
        func start() -> Task<Void, Never> {
            Task {
                await coordinator.run(
                    sessionID: "s",
                    events: { probe.events() },
                    isExternalSyncRunning: { probe.externalSyncRunning },
                    sync: { probe.sync() },
                )
            }
        }

        let first = start()
        let didCatchUp = await probe.waitUntil { probe.syncs == 1 && probe.continuation != nil }
        XCTAssertTrue(didCatchUp)
        probe.continuation?.yield(.connected)
        for _ in 0 ..< 5 {
            probe.continuation?.yield(.libraryChanged)
            try? await Task.sleep(for: .milliseconds(10))
        }
        let didDebounce = await probe.waitUntil { probe.syncs == 2 }
        XCTAssertTrue(didDebounce)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.syncs, 2, "event burst must collapse into one sync")
        first.cancel()
        await first.value

        // Re-entering the foreground right after a sync must not sync again.
        let second = start()
        try? await Task.sleep(for: .milliseconds(100))
        second.cancel()
        await second.value
        XCTAssertEqual(probe.syncs, 2)
    }

    func testAutoSyncReconnectsWithBackoffAndPollsWhileSocketUnavailable() async {
        let probe = AutoSyncProbe()
        var policy = fastPolicy()
        policy.minimumCatchUpInterval = .milliseconds(50)
        let coordinator = LibraryAutoSyncCoordinator(policy: policy)
        let task = Task {
            await coordinator.run(
                sessionID: "s",
                events: {
                    probe.connects += 1
                    throw JellyfinError.notAuthenticated
                },
                isExternalSyncRunning: { false },
                sync: { probe.sync() },
            )
        }
        try? await Task.sleep(for: .milliseconds(450))
        task.cancel()
        await task.value
        XCTAssertTrue((4 ... 12).contains(probe.connects), "reconnects: \(probe.connects)")
        XCTAssertTrue((2 ... 6).contains(probe.syncs), "bounded fallback polls: \(probe.syncs)")
    }

    func testAutoSyncSkipsForegroundWhenAnotherSyncWasRunning() async {
        let probe = AutoSyncProbe()
        probe.externalSyncRunning = true
        let coordinator = LibraryAutoSyncCoordinator(policy: fastPolicy())
        let task = Task {
            await coordinator.run(
                sessionID: "s",
                events: { probe.events() },
                isExternalSyncRunning: { probe.externalSyncRunning },
                sync: { probe.sync() },
            )
        }
        try? await Task.sleep(for: .milliseconds(60))
        probe.externalSyncRunning = false
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(probe.syncs, 0, "the finished external sync already refreshed the library")
        probe.continuation?.yield(.libraryChanged)
        let didSync = await probe.waitUntil { probe.syncs == 1 }
        XCTAssertTrue(didSync)
        task.cancel()
        await task.value
    }
}

// MARK: - Regressions: deferred catch-up, retries, account switching

@MainActor
extension ShioriTests {
    func testAutoSyncCatchesUpAfterBriefDisconnectInsteadOfDropping() async {
        let probe = AutoSyncProbe()
        var policy = fastPolicy()
        policy.minimumCatchUpInterval = .milliseconds(150)
        policy.fallbackPollInterval = .seconds(30)
        let task = startAutoSync(LibraryAutoSyncCoordinator(policy: policy), probe: probe)
        let didCatchUp = await probe.waitUntil { probe.syncs == 1 && probe.continuation != nil }
        XCTAssertTrue(didCatchUp)
        probe.continuation?.yield(.connected)
        probe.continuation?.finish() // Brief drop, well inside `minimumCatchUpInterval`.
        let didReconnect = await probe.waitUntil { probe.connects == 2 }
        XCTAssertTrue(didReconnect)
        probe.continuation?.yield(.connected)
        XCTAssertEqual(probe.syncs, 1, "the reconnect catch-up is deferred to the rate limit, not run at once")
        let didCatchUpAgain = await probe.waitUntil { probe.syncs == 2 }
        XCTAssertTrue(didCatchUpAgain, "events missed while disconnected must still be caught up")
        task.cancel()
        await task.value
    }

    func testAutoSyncCatchesUpEventsMissedWhileBackgrounded() async {
        let probe = AutoSyncProbe()
        var policy = fastPolicy()
        policy.minimumCatchUpInterval = .milliseconds(150)
        let coordinator = LibraryAutoSyncCoordinator(policy: policy)
        let first = startAutoSync(coordinator, probe: probe)
        let didCatchUp = await probe.waitUntil { probe.syncs == 1 }
        XCTAssertTrue(didCatchUp)
        first.cancel()
        await first.value

        // Back in the foreground soon after: deferred to the rate limit, but never skipped.
        let second = startAutoSync(coordinator, probe: probe)
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(probe.syncs, 1)
        let didCatchUpAgain = await probe.waitUntil { probe.syncs == 2 }
        XCTAssertTrue(didCatchUpAgain, "changes made while backgrounded must be caught up")
        second.cancel()
        await second.value
    }

    func testAutoSyncRetriesFailedSyncWithBackoffWhileSocketHealthy() async {
        let probe = AutoSyncProbe()
        probe.outcomes = [false, false, true]
        var policy = fastPolicy()
        policy.syncRetryInitialDelay = .milliseconds(20)
        policy.syncRetryMaxDelay = .milliseconds(40)
        let task = startAutoSync(LibraryAutoSyncCoordinator(policy: policy), probe: probe)
        let didConnect = await probe.waitUntil { probe.continuation != nil }
        XCTAssertTrue(didConnect)
        probe.continuation?.yield(.connected)
        let didRecover = await probe.waitUntil { probe.syncs == 3 }
        XCTAssertTrue(didRecover, "failed syncs must be retried even while the socket is healthy")
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(probe.syncs, 3, "retries stop once a sync succeeds")
        task.cancel()
        await task.value
    }

    func testAutoSyncDoesNotHammerServerOnRepeatedHandshakeAndSyncFailures() async {
        let probe = AutoSyncProbe()
        probe.outcomes = Array(repeating: false, count: 100)
        var policy = fastPolicy()
        policy.minimumCatchUpInterval = .zero
        policy.fallbackPollInterval = .milliseconds(50)
        policy.initialBackoff = .milliseconds(10)
        policy.maxBackoff = .milliseconds(10)
        policy.syncRetryInitialDelay = .milliseconds(40)
        policy.syncRetryMaxDelay = .milliseconds(160)
        let coordinator = LibraryAutoSyncCoordinator(policy: policy)
        let task = Task {
            await coordinator.run(
                sessionID: "s",
                events: {
                    probe.connects += 1
                    throw JellyfinError.notAuthenticated
                },
                isExternalSyncRunning: { false },
                sync: { probe.sync() },
            )
        }
        try? await Task.sleep(for: .milliseconds(400))
        task.cancel()
        await task.value
        XCTAssertGreaterThanOrEqual(probe.connects, 10, "handshakes keep being retried")
        // Polling every failed handshake (or every fallback tick) would be ~8+; failure backoff keeps it to ~4.
        XCTAssertTrue((2 ... 5).contains(probe.syncs), "failing syncs back off: \(probe.syncs)")
    }

    func testAutoSyncAccountSwitchDuringOldSyncStillRefreshesNewSession() async {
        await assertAccountSwitchRefreshesNewSession(eventDuringOldSync: false)
        await assertAccountSwitchRefreshesNewSession(eventDuringOldSync: true)
    }

    private func assertAccountSwitchRefreshesNewSession(eventDuringOldSync: Bool) async {
        let shared = AutoSyncProbe()
        let probeA = AutoSyncProbe()
        let probeB = AutoSyncProbe()
        probeA.gateOpen = false
        let coordinator = LibraryAutoSyncCoordinator(policy: fastPolicy())
        let runA = startAutoSync(coordinator, sessionID: "a", probe: probeA, shared: shared)
        let didStartA = await probeA.waitUntil { shared.externalSyncRunning }
        XCTAssertTrue(didStartA)
        runA.cancel() // Account switch while A's shielded sync is still running.

        let runB = startAutoSync(coordinator, sessionID: "b", probe: probeB, shared: shared)
        let didConnectB = await probeB.waitUntil { probeB.continuation != nil }
        XCTAssertTrue(didConnectB)
        if eventDuringOldSync {
            probeB.continuation?.yield(.connected)
            probeB.continuation?.yield(.libraryChanged)
        }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(probeB.syncs, 0, "must not overlap the old account's sync")
        probeA.gateOpen = true
        let didRefreshB = await probeB.waitUntil { probeB.syncs == 1 }
        XCTAssertTrue(didRefreshB, "the new account must refresh once the old account's sync ends")
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(probeA.syncs, 1)
        XCTAssertEqual(probeB.syncs, 1, "one sync covers the catch-up and any event that arrived meanwhile")
        runB.cancel()
        await runB.value
        await runA.value
    }
}
