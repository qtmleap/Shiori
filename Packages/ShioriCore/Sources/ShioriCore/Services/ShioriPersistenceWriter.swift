import Foundation
import SwiftData

/// Main-actor write queue in front of `ShioriPersistenceActor`.
///
/// - Writes are merged into one pending `PersistenceBatch` (latest wins per key) and drained after a short
///   coalescing delay as a single background transaction.
/// - Drains are chained, so transactions always land in enqueue order (no stale page overwriting a newer one).
/// - A failed transaction is rolled back and its batch is carried forward *under* newer writes (the next drain, or
///   `pending` when nothing followed), so nothing is lost and stale values never replay over newer ones. Failures are
///   not retried automatically; the next enqueue / `flush()` retries.
/// - Every enqueue gets a sequence number; `waitForCommit(upTo:)` is the durability barrier that must pass before
///   anything depending on the write (e.g. an HTTP push) leaves the device.
/// - Call `flush()` when backgrounding / closing the reader; it reports the failure, if any.
@MainActor
public final class ShioriPersistenceWriter {
    private struct DrainResult: Sendable {
        /// The batch that could not be committed (already merged with any carried-over predecessor).
        var unapplied: PersistenceBatch?
        var error: (any Error)?
        /// Highest enqueue sequence known to be on disk after this drain (inherited from its predecessor on failure).
        var committedSequence: Int64 = 0
    }

    public let container: ModelContainer
    private let actorTask: Task<ShioriPersistenceActor, Never>
    private var pending = PersistenceBatch()
    private var debounceTask: Task<Void, Never>?
    private var tail: Task<DrainResult, Never>?
    private var nextBatchSequence: Int64 = 0
    /// Every enqueue up to this sequence has been committed.
    public private(set) var committedSequence: Int64 = 0
    public var coalescingDelayNanoseconds: UInt64
    /// Error of the most recent transaction (`nil` once a transaction commits).
    public private(set) var lastWriteError: (any Error)?
    /// Called with the error of every transaction that nothing newer superseded, or `nil` when it was committed.
    var onTransactionSettled: (@MainActor ((any Error)?) -> Void)?
    /// When `true` every enqueue is dropped (set after a failed launch load so an unreadable store is never
    /// overwritten with a partial library).
    public var isReadOnly = false
    private var isShutDown = false

    public init(container: ModelContainer, coalescingDelay: TimeInterval = 0.4) {
        self.container = container
        coalescingDelayNanoseconds = UInt64(max(0, coalescingDelay) * 1_000_000_000)
        actorTask = Task.detached(priority: .utility) {
            ShioriPersistenceActor(modelContainer: container)
        }
    }

    /// The background actor (created off the main thread).
    public func persistenceActor() async -> ShioriPersistenceActor {
        await actorTask.value
    }

    public var hasPendingWrites: Bool {
        !pending.isEmpty || tail != nil
    }

    /// Queues a write and returns its sequence, or `nil` when the store is read-only and the write was dropped.
    @discardableResult
    public func enqueue(_ mutate: (inout PersistenceBatch) -> Void) -> Int64? {
        guard !isReadOnly else { return nil }
        mutate(&pending)
        nextBatchSequence += 1
        scheduleDrain()
        return nextBatchSequence
    }

    public func upsertBook(_ item: MangaItem) {
        enqueue { $0.upsertBook(item) }
    }

    /// Returns the sequence to pass to `waitForCommit(upTo:)`, or `nil` when nothing was queued.
    @discardableResult
    public func upsertBooks(_ items: [MangaItem]) -> Int64? {
        guard !items.isEmpty else { return nil }
        return enqueue { batch in items.forEach { batch.upsertBook($0) } }
    }

    private func scheduleDrain() {
        guard debounceTask == nil else { return }
        let delay = coalescingDelayNanoseconds
        debounceTask = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            // Whoever cancelled this has drained the batch already, or is shutting down.
            guard !Task.isCancelled, let self else { return }
            debounceTask = nil
            drainNow()
        }
    }

    /// Hands the pending batch to the background actor immediately (non-blocking).
    public func drainNow() {
        debounceTask?.cancel()
        debounceTask = nil
        guard !pending.isEmpty else { return }
        let newer = pending
        pending = PersistenceBatch()
        let targetSequence = nextBatchSequence
        let previous = tail
        let actorTask = actorTask
        let task = Task.detached(priority: .utility) { () -> DrainResult in
            let prior = await previous?.value
            var batch = newer
            if let carried = prior?.unapplied {
                batch = carried
                batch.merge(newer: newer)
            }
            do {
                try await actorTask.value.apply(batch)
                return DrainResult(committedSequence: targetSequence)
            } catch {
                return DrainResult(
                    unapplied: batch,
                    error: error,
                    committedSequence: prior?.committedSequence ?? 0,
                )
            }
        }
        tail = task
        Task { [weak self] in
            let result = await task.value
            self?.settle(task, result)
        }
    }

    /// Stops accepting writes and returns once no transaction runs any more, so the container can be released and its
    /// files touched. Writes that could not be committed are dropped. The writer cannot be used again.
    func quiesceAndShutdown() async {
        isReadOnly = true
        isShutDown = true
        debounceTask?.cancel()
        debounceTask = nil
        while let current = tail {
            let result = await current.value
            settle(current, result)
        }
        pending = PersistenceBatch()
        await actorTask.value.waitUntilIdle()
    }

    /// Records the outcome of `task`. If no later drain consumed its failed batch, it goes back under `pending`.
    private func settle(_ task: Task<DrainResult, Never>, _ result: DrainResult) {
        committedSequence = max(committedSequence, result.committedSequence)
        guard tail == task else { return }
        tail = nil
        lastWriteError = result.error
        if var carried = result.unapplied {
            carried.merge(newer: pending)
            pending = carried
        }
        onTransactionSettled?(result.error)
    }

    /// Drains everything and waits until all queued transactions finished; throws if the last one failed (its
    /// batch stays queued for the next drain).
    public func flush() async throws {
        guard !isShutDown else { throw PersistenceWriteError.readOnlyStore }
        drainNow()
        var last: DrainResult?
        while let current = tail {
            let result = await current.value
            settle(current, result)
            last = result
        }
        if let error = last?.error {
            throw error
        }
        // Nothing queued or in flight: also covers enqueues whose closure changed nothing.
        if !hasPendingWrites {
            committedSequence = nextBatchSequence
        }
    }

    /// Returns once the write that got `sequence` from `enqueue` is on disk; throws when it could not be saved.
    public func waitForCommit(upTo sequence: Int64) async throws {
        guard !isReadOnly else { throw PersistenceWriteError.readOnlyStore }
        let target = min(sequence, nextBatchSequence)
        while committedSequence < target {
            do {
                try await flush()
            } catch {
                // A later write failed, but the awaited one had already been committed.
                guard committedSequence >= target else { throw error }
            }
        }
    }
}

extension PersistenceBatch {
    /// Replays `newer` on top of `self` (newer wins per key), mirroring the order `ShioriPersistenceActor` applies
    /// a batch in: deletes before upserts, replacements before per-key history changes.
    mutating func merge(newer: PersistenceBatch) {
        newer.bookDeletes.forEach { deleteBook(id: $0) }
        newer.bookUpserts.values.forEach { upsertBook($0) }

        newer.bookmarkDeletesForBooks.forEach { deleteBookmarks(forBookId: $0) }
        newer.bookmarkDeletes.forEach { deleteBookmark(id: $0) }
        newer.bookmarkUpserts.values.forEach { upsertBookmark($0) }

        if let replacement = newer.historyReplacement {
            replaceHistory(replacement)
        }
        newer.historyDeletesForBooks.forEach { deleteHistory(forBookId: $0) }
        newer.historyUpserts.values.forEach { upsertHistory($0) }

        if let shelves = newer.shelvesReplacement {
            replaceShelves(shelves)
        }
        folderSaves.merge(newer.folderSaves) { _, latest in latest }

        newer.pendingMutationDeletesForBooks.forEach { deletePendingMutations(forBookId: $0) }
        newer.pendingMutationDeletes.forEach { deletePendingMutation(storageKey: $0) }
        newer.pendingMutationUpserts.values.forEach { upsertPendingMutation($0) }
    }
}
