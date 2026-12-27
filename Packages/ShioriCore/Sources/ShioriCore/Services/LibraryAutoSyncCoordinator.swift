import Foundation

/// Decides *when* the Jellyfin library should be re-synced automatically while the app is in the foreground.
///
/// Coverage is tracked with monotonic marks: every moment at which server changes may have gone unseen (run start,
/// reconnect, degraded polling) or were announced (`LibraryChanged`) bumps `changeMark`, and a *successful* sync covers
/// every mark taken before it started. A need is never dropped, only deferred:
///
/// - Catch-up (foreground, reconnect, degraded polling, retries) waits `minimumCatchUpInterval` after the last success,
///   or a capped exponential backoff after a failure, so scene bounces, flapping sockets and failing servers stay cheap.
/// - Live: each `LibraryChanged` is debounced (with a max wait so an event storm cannot starve the sync).
/// - Degraded: reconnects with exponential backoff and polls at most every `fallbackPollInterval`.
///
/// A run is owned by the caller (`SwiftUI.task(id:)`); cancelling it retires that run's timers only. The sync itself
/// is shielded from cancellation so a half-finished catalog merge is never interrupted, and its result is credited
/// only to the session that started it.
@MainActor
public final class LibraryAutoSyncCoordinator {
    public struct Policy: Sendable {
        /// Quiet period after the last `LibraryChanged` before syncing.
        public var debounce: Duration = .seconds(3)
        /// Upper bound on how long continuous events may postpone a sync.
        public var maxDebounce: Duration = .seconds(30)
        /// Foreground/reconnect catch-up is deferred until this long after the last successful sync.
        public var minimumCatchUpInterval: Duration = .seconds(60)
        /// Short pause before the foreground catch-up so a sync started by a login flow is seen first.
        public var foregroundSettleDelay: Duration = .milliseconds(500)
        /// Polling interval while the socket is unavailable.
        public var fallbackPollInterval: Duration = .seconds(300)
        public var initialBackoff: Duration = .seconds(2)
        public var maxBackoff: Duration = .seconds(60)
        /// A connection must stay up this long before the backoff resets.
        public var stableConnectionDuration: Duration = .seconds(10)
        /// How often to re-check whether another sync (pull-to-refresh, login) has finished.
        public var busyPollInterval: Duration = .milliseconds(500)
        /// Give up waiting for another app-initiated sync after this long (and try again later).
        public var busyWaitLimit: Duration = .seconds(120)
        /// First retry delay after a failed sync; doubles with each consecutive failure.
        public var syncRetryInitialDelay: Duration = .seconds(5)
        /// Upper bound on the retry delay after repeated failures.
        public var syncRetryMaxDelay: Duration = .seconds(300)

        public init() {}
    }

    enum Trigger {
        case catchUp
        case event
    }

    private enum IdleOutcome {
        case idle
        /// An app-initiated sync was running; `mark` is the change mark when it was first observed.
        case idleAfterExternal(mark: Int)
        case gaveUp
    }

    /// One `run(...)` call: its closures and timers. A retired run never starts or schedules a sync.
    @MainActor
    private final class Run {
        let sessionEpoch: Int
        let isExternalSyncRunning: @MainActor () -> Bool
        let lastSyncSucceeded: @MainActor () -> Bool
        let sync: @MainActor () async -> Bool
        var isRetired = false
        var pendingSince: Date?
        var debounceTask: Task<Void, Never>?
        var catchUpAt: Date?
        var catchUpTask: Task<Void, Never>?

        init(
            sessionEpoch: Int,
            isExternalSyncRunning: @escaping @MainActor () -> Bool,
            lastSyncSucceeded: @escaping @MainActor () -> Bool,
            sync: @escaping @MainActor () async -> Bool,
        ) {
            self.sessionEpoch = sessionEpoch
            self.isExternalSyncRunning = isExternalSyncRunning
            self.lastSyncSucceeded = lastSyncSucceeded
            self.sync = sync
        }

        func retire() {
            isRetired = true
            debounceTask?.cancel()
            debounceTask = nil
            pendingSince = nil
            catchUpTask?.cancel()
            catchUpTask = nil
            catchUpAt = nil
        }
    }

    let policy: Policy
    private let sleep: @Sendable (Duration) async throws -> Void
    private let now: @Sendable () -> Date

    // Session-scoped: kept across runs of one session, reset on account/server switch.
    private var sessionID: String?
    private var sessionEpoch = 0
    private var changeMark = 0
    private var coveredMark = 0
    private var lastEventMark = 0
    private var consecutiveFailures = 0
    /// When the last sync attempt (own or observed external) finished.
    private var lastAttemptAt: Date?
    private var nextCatchUpAllowedAt: Date?

    // Coordinator-scoped.
    private var currentRun: Run?
    private var isOwnSyncRunning = false

    public init(
        policy: Policy = Policy(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @Sendable () -> Date = { Date() },
    ) {
        self.policy = policy
        self.sleep = sleep
        self.now = now
    }

    /// Runs until cancelled. Call once per (foreground ∧ connected ∧ session) period.
    ///
    /// - Parameters:
    ///   - lastSyncSucceeded: Whether the most recently finished sync (any initiator) succeeded; consulted after
    ///     waiting for an app-initiated sync instead of starting one.
    ///   - sync: Performs one full sync and reports whether it succeeded (failures are retried with backoff).
    public func run(
        sessionID: String,
        events: @escaping @MainActor () throws -> AsyncThrowingStream<JellyfinLibraryEvent, Error>,
        isExternalSyncRunning: @escaping @MainActor () -> Bool,
        lastSyncSucceeded: @escaping @MainActor () -> Bool = { true },
        sync: @escaping @MainActor () async -> Bool,
    ) async {
        beginSession(sessionID)
        currentRun?.retire()
        let run = Run(
            sessionEpoch: sessionEpoch,
            isExternalSyncRunning: isExternalSyncRunning,
            lastSyncSucceeded: lastSyncSucceeded,
            sync: sync,
        )
        currentRun = run
        defer {
            run.retire()
            if currentRun === run {
                currentRun = nil
            }
        }
        // Changes made while backgrounded (or before the first run) were never announced to us.
        markGap()
        armCatchUp(run, notBefore: date(after: policy.foregroundSettleDelay))
        await socketLoop(run, events: events)
    }

    private func beginSession(_ id: String) {
        guard sessionID != id else { return }
        sessionID = id
        sessionEpoch += 1
        coveredMark = changeMark
        lastEventMark = changeMark
        consecutiveFailures = 0
        lastAttemptAt = nil
        nextCatchUpAllowedAt = nil
    }

    private func isLive(_ run: Run) -> Bool {
        !run.isRetired && currentRun === run && run.sessionEpoch == sessionEpoch
    }

    private func markGap() {
        changeMark += 1
    }

    // MARK: - Socket

    /// Never awaits a sync, so cancellation tears the run down promptly even while a shielded sync is in flight.
    private func socketLoop(
        _ run: Run,
        events: @MainActor () throws -> AsyncThrowingStream<JellyfinLibraryEvent, Error>,
    ) async {
        var attempt = 0
        var hadDisconnect = false
        while !Task.isCancelled {
            var connectedAt: Date?
            do {
                for try await event in try events() {
                    switch event {
                        case .connected:
                            connectedAt = now()
                            // A slow first handshake can also miss changes after the initial fetch began.
                            let started = isOwnSyncRunning || run.isExternalSyncRunning() || lastAttemptAt != nil
                            guard hadDisconnect || started else { break }
                            // Changes made while the socket was down were never announced: defer, never drop.
                            markGap()
                            armCatchUp(run, notBefore: date(after: policy.debounce))
                        case .libraryChanged:
                            changeMark += 1
                            lastEventMark = changeMark
                            scheduleEventSync(run)
                    }
                }
            } catch {
                // Fall through to backoff / fallback; cancellation is handled by the loop condition.
            }
            guard !Task.isCancelled else { return }
            hadDisconnect = true

            if let connectedAt, now().timeIntervalSince(connectedAt) >= policy.stableConnectionDuration.timeInterval {
                attempt = 0
            }
            attempt += 1
            pollWhileDegraded(run)
            do { try await sleep(backoff(forAttempt: attempt)) } catch { return }
        }
    }

    /// While the socket is down nothing is announced, so poll — but at most every `fallbackPollInterval` since the
    /// last attempt, never on every failed handshake.
    private func pollWhileDegraded(_ run: Run) {
        // No attempt yet: the foreground catch-up is already pending. A running sync will stamp the attempt.
        guard !isOwnSyncRunning, let lastAttemptAt,
              now().timeIntervalSince(lastAttemptAt) >= policy.fallbackPollInterval.timeInterval
        else {
            return
        }
        markGap()
        armCatchUp(run, notBefore: now())
    }

    func backoff(forAttempt attempt: Int) -> Duration {
        Self.exponential(initial: policy.initialBackoff, cap: policy.maxBackoff, attempt: attempt)
    }

    func retryDelay(afterFailures failures: Int) -> Duration {
        Self.exponential(initial: policy.syncRetryInitialDelay, cap: policy.syncRetryMaxDelay, attempt: failures)
    }

    // MARK: - Scheduling

    private func scheduleEventSync(_ run: Run) {
        let current = now()
        let since = run.pendingSince ?? current
        run.pendingSince = since
        let remainingBudget = policy.maxDebounce.timeInterval - current.timeIntervalSince(since)
        let delay = min(policy.debounce.timeInterval, max(0, remainingBudget))
        run.debounceTask?.cancel()
        run.debounceTask = Task { [weak self] in
            guard let self else { return }
            do { try await sleep(.seconds(delay)) } catch { return }
            guard !Task.isCancelled, isLive(run) else { return }
            run.pendingSince = nil
            run.debounceTask = nil
            await performIfNeeded(run, .event)
        }
    }

    /// Arms (or keeps an earlier) catch-up no sooner than `notBefore` and the current rate limit.
    private func armCatchUp(_ run: Run, notBefore: Date) {
        guard isLive(run) else { return }
        let fireAt = max(notBefore, nextCatchUpAllowedAt ?? .distantPast)
        if run.catchUpTask != nil, let scheduled = run.catchUpAt, scheduled <= fireAt {
            return
        }
        run.catchUpTask?.cancel()
        run.catchUpAt = fireAt
        run.catchUpTask = Task { [weak self] in
            guard let self else { return }
            let delay = max(0, fireAt.timeIntervalSince(now()))
            do { try await sleep(.seconds(delay)) } catch { return }
            guard !Task.isCancelled, isLive(run) else { return }
            run.catchUpAt = nil
            run.catchUpTask = nil
            await performIfNeeded(run, .catchUp)
        }
    }

    private func date(after duration: Duration) -> Date {
        now().addingTimeInterval(duration.timeInterval)
    }
}

// MARK: - Sync execution

extension LibraryAutoSyncCoordinator {
    /// Runs one sync if anything is uncovered, never overlapping another (own or app-initiated).
    ///
    /// A finished app-initiated sync covers missed-event gaps, but not announced events (the running one may predate
    /// them). Catch-ups, and every trigger while failing, respect the rate limit / retry backoff.
    private func performIfNeeded(_ run: Run, _ trigger: Trigger) async {
        guard isLive(run) else { return }
        let outcome = await waitUntilIdle(run)
        guard isLive(run) else { return }
        switch outcome {
            case .gaveUp:
                // Something is stuck; keep the need and look again later instead of dropping it.
                armCatchUp(run, notBefore: date(after: policy.syncRetryInitialDelay))
                return
            case let .idleAfterExternal(mark):
                creditExternalSync(upTo: mark, succeeded: run.lastSyncSucceeded())
            case .idle:
                break
        }
        guard changeMark > coveredMark else { return }
        if trigger == .catchUp || consecutiveFailures > 0, let allowed = nextCatchUpAllowedAt, now() < allowed {
            armCatchUp(run, notBefore: allowed)
            return
        }
        await runOwnSync(run)
    }

    /// Waits for any running sync. Our own sync (from any session or run) is never mistaken for an app-initiated
    /// one even though it raises the same shared "syncing" flag, so it can never be credited to another session.
    private func waitUntilIdle(_ run: Run) async -> IdleOutcome {
        var externalMark: Int?
        var elapsed = Duration.zero
        while true {
            if isOwnSyncRunning {
                // Always finishes (shielded); does not count toward the external wait limit.
            } else if run.isExternalSyncRunning() {
                externalMark = externalMark ?? changeMark
                guard elapsed < policy.busyWaitLimit else { return .gaveUp }
                elapsed += policy.busyPollInterval
            } else {
                break
            }
            guard isLive(run) else { return .gaveUp }
            do { try await sleep(policy.busyPollInterval) } catch { return .gaveUp }
        }
        guard let externalMark else { return .idle }
        return .idleAfterExternal(mark: externalMark)
    }

    private func creditExternalSync(upTo mark: Int, succeeded: Bool) {
        lastAttemptAt = now()
        guard succeeded else {
            recordFailure()
            return
        }
        // An announced change may postdate the external fetch; only our own sync may cover it.
        if lastEventMark <= coveredMark {
            coveredMark = max(coveredMark, mark)
        }
        recordSuccess()
    }

    private func runOwnSync(_ run: Run) async {
        isOwnSyncRunning = true
        let epoch = run.sessionEpoch
        let snapshot = changeMark
        let work = run.sync
        // Unstructured so cancelling the run (background, sign-out) never aborts a catalog merge halfway. Bookkeeping
        // happens inside, so it is recorded even when the awaiting run was retired meanwhile.
        await Task { @MainActor [weak self] in
            let succeeded = await work()
            self?.finishOwnSync(epoch: epoch, snapshot: snapshot, succeeded: succeeded)
        }.value
    }

    private func finishOwnSync(epoch: Int, snapshot: Int, succeeded: Bool) {
        isOwnSyncRunning = false
        // A previous account's sync says nothing about the current session.
        guard epoch == sessionEpoch else { return }
        lastAttemptAt = now()
        if succeeded {
            coveredMark = max(coveredMark, snapshot)
            recordSuccess()
        } else {
            recordFailure()
        }
        // Failed (retry with backoff, even with a healthy socket) or changes arrived meanwhile.
        if changeMark > coveredMark, let run = currentRun, isLive(run) {
            armCatchUp(run, notBefore: now())
        }
    }

    private func recordSuccess() {
        consecutiveFailures = 0
        nextCatchUpAllowedAt = date(after: policy.minimumCatchUpInterval)
    }

    private func recordFailure() {
        consecutiveFailures += 1
        nextCatchUpAllowedAt = date(after: retryDelay(afterFailures: consecutiveFailures))
    }

    private static func exponential(initial: Duration, cap: Duration, attempt: Int) -> Duration {
        let exponent = max(0, min(attempt - 1, 16))
        let scaled = initial.timeInterval * pow(2, Double(exponent))
        return .seconds(min(scaled, cap.timeInterval))
    }
}

extension Duration {
    var timeInterval: Double {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}
