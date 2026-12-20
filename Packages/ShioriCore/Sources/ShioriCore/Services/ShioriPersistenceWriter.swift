import Foundation
import SwiftData

/// Main-actor write queue in front of `ShioriPersistenceActor`.
///
/// - Writes are merged into one pending `PersistenceBatch` (latest wins per key) and drained after a short
///   coalescing delay as a single background transaction.
/// - Drains are chained, so transactions always land in enqueue order (no stale page overwriting a newer one).
/// - Call `flush()` when backgrounding / closing the reader.
@MainActor
public final class ShioriPersistenceWriter {
    public let container: ModelContainer
    private let actorTask: Task<ShioriPersistenceActor, Never>
    private var pending = PersistenceBatch()
    private var debounceTask: Task<Void, Never>?
    private var tail: Task<Void, Never>?
    public var coalescingDelayNanoseconds: UInt64

    public init(container: ModelContainer, coalescingDelay: TimeInterval = 0.4) {
        self.container = container
        self.coalescingDelayNanoseconds = UInt64(max(0, coalescingDelay) * 1_000_000_000)
        self.actorTask = Task.detached(priority: .utility) {
            ShioriPersistenceActor(modelContainer: container)
        }
    }

    /// The background actor (created off the main thread).
    public func persistenceActor() async -> ShioriPersistenceActor {
        await actorTask.value
    }

    public var hasPendingWrites: Bool { !pending.isEmpty || tail != nil }

    public func enqueue(_ mutate: (inout PersistenceBatch) -> Void) {
        mutate(&pending)
        scheduleDrain()
    }

    public func upsertBook(_ item: MangaItem) { enqueue { $0.upsertBook(item) } }
    public func upsertBooks(_ items: [MangaItem]) {
        guard !items.isEmpty else { return }
        enqueue { batch in items.forEach { batch.upsertBook($0) } }
    }

    private func scheduleDrain() {
        guard debounceTask == nil else { return }
        let delay = coalescingDelayNanoseconds
        debounceTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard let self else { return }
            self.debounceTask = nil
            self.drainNow()
        }
    }

    /// Hands the pending batch to the background actor immediately (non-blocking).
    public func drainNow() {
        debounceTask?.cancel()
        debounceTask = nil
        guard !pending.isEmpty else { return }
        let batch = pending
        pending = PersistenceBatch()
        let previous = tail
        let actorTask = actorTask
        let task = Task.detached(priority: .utility) {
            await previous?.value
            let actor = await actorTask.value
            await actor.apply(batch)
        }
        tail = task
        Task { [weak self] in
            await task.value
            guard let self, self.tail == task else { return }
            self.tail = nil
        }
    }

    /// Drains everything and waits until all queued transactions are committed.
    public func flush() async {
        drainNow()
        while let current = tail {
            await current.value
            if tail == current { tail = nil }
        }
    }
}
