import Foundation

/// The flush currently running, and the login it runs for.
struct ActiveOutboxFlush {
    let sessionKey: JellyfinSyncSessionKey
    let recency: OutboxRecencyPolicy
    let task: Task<OutboxFlushReport, Never>
}

/// Whether progress edits are checked against the server's state before they are sent. Shared by reference, so a caller
/// that joins a running flush can still make it stricter; read right before each send.
@MainActor
final class OutboxRecencyPolicy {
    var checkServerRecency: Bool

    init(checkServerRecency: Bool) {
        self.checkServerRecency = checkServerRecency
    }
}

/// The automatic retries of one edit that failed for a reason that may pass.
struct OutboxRetryEntry {
    /// Retries scheduled so far.
    var attempt: Int
    /// `nil` once all retries were used: the edit then waits for the next flush someone else requests.
    var nextRetryAt: ContinuousClock.Instant?
}

/// Every edit has its own retry budget, so neither the success nor the failure of one affects the retries of another.
/// They share a single timer, set to the earliest deadline, which flushes the whole outbox.
extension LibraryStore {
    /// Keeps the retries in step with what became of an attempt to send the edit of `key`.
    func updateOutboxRetry(for key: PendingRemoteMutationKey, after outcome: PushOutcome) {
        if outcome.isTransientFailure {
            scheduleOutboxBackoff(for: key)
        } else if outcome.makesRetryPointless {
            clearOutboxRetry(for: key)
        } else if case .abortAuth = outcome {
            // Nothing gets through until the user signs in again.
            resetOutboxBackoff()
        }
    }

    /// Schedules the next retry of the edit, unless one is still ahead or all were used.
    func scheduleOutboxBackoff(for key: PendingRemoteMutationKey) {
        guard pendingRemoteMutations[key] != nil else { return }
        // An edit sent in between, e.g. by turning a page, does not use up a retry.
        if outboxRetryState[key]?.nextRetryAt.map({ $0 > ContinuousClock.now }) != true {
            useOutboxRetry(for: key)
        }
        rescheduleOutboxBackoffIfNeeded()
    }

    private func useOutboxRetry(for key: PendingRemoteMutationKey) {
        let attempt = outboxRetryState[key]?.attempt ?? 0
        outboxRetryState[key] = if attempt < outboxBackoffDelays.count {
            OutboxRetryEntry(attempt: attempt + 1, nextRetryAt: ContinuousClock.now + outboxBackoffDelays[attempt])
        } else {
            OutboxRetryEntry(attempt: attempt, nextRetryAt: nil)
        }
    }

    /// Forgets the retries of one edit. The timer keeps running for the others.
    func clearOutboxRetry(for key: PendingRemoteMutationKey) {
        outboxRetryState[key] = nil
        if earliestOutboxRetry == nil {
            cancelOutboxBackoffTimer()
        }
    }

    /// Makes sure the timer fires at the earliest deadline. While a flush runs this waits until it is done.
    func rescheduleOutboxBackoffIfNeeded() {
        outboxRetryState = outboxRetryState.filter { pendingRemoteMutations[$0.key] != nil }
        guard let earliest = earliestOutboxRetry else {
            cancelOutboxBackoffTimer()
            return
        }
        guard activeOutboxFlush == nil else { return }
        if outboxBackoffTask != nil, let deadline = outboxBackoffDeadline, deadline <= earliest {
            return
        }
        outboxBackoffTask?.cancel()
        outboxBackoffDeadline = earliest
        outboxBackoffTask = Task { @MainActor [weak self] in
            try? await Task.sleep(until: earliest, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            outboxBackoffTask = nil
            outboxBackoffDeadline = nil
            await flushPendingRemoteMutations(checkServerRecency: true)
        }
    }

    /// Stops the timer while a flush runs, but keeps the retries: the flush may not get to every edit.
    func cancelOutboxBackoffTimer() {
        outboxBackoffTask?.cancel()
        outboxBackoffTask = nil
        outboxBackoffDeadline = nil
    }

    /// Call after a flush. A retry that was due when it started and is still due was not even tried, because an earlier
    /// edit stopped the flush. It counts as used; otherwise the timer would fire again at once, without end.
    func resumeOutboxBackoff(afterFlushStartedAt start: ContinuousClock.Instant) {
        for (key, entry) in outboxRetryState {
            if let nextRetryAt = entry.nextRetryAt, nextRetryAt <= start {
                useOutboxRetry(for: key)
            }
        }
        rescheduleOutboxBackoffIfNeeded()
    }

    /// Forgets all retries, e.g. because the login changed or everything is about to be sent anyway.
    func resetOutboxBackoff() {
        outboxRetryState.removeAll()
        cancelOutboxBackoffTimer()
    }

    private var earliestOutboxRetry: ContinuousClock.Instant? {
        outboxRetryState.values.compactMap(\.nextRetryAt).min()
    }
}
