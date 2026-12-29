import Foundation
import os
import SwiftData

/// Background SwiftData model actor: every write from `LibraryStore` lands here, off the main thread,
/// coalesced into a single `save()` per `PersistenceBatch`.
///
/// Conforms to SwiftData's `ModelActor` but pins its executor to a private `DispatchSerialQueue`
/// (instead of the `@ModelActor` macro's `DefaultSerialModelExecutor`, which was observed executing on the
/// main thread on iOS 18 even when created from a detached task). The `ModelContext` is created on that queue,
/// so every actor-isolated method — and all SwiftData work — runs off the main thread.
public actor ShioriPersistenceActor: ModelActor {
    public nonisolated let modelContainer: ModelContainer
    public nonisolated let modelExecutor: any ModelExecutor
    private nonisolated let queue: DispatchSerialQueue
    private static let logger = Logger(subsystem: "jp.qleap.shiori", category: "ShioriPersistenceActor")

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    public init(modelContainer: ModelContainer) {
        let queue = DispatchSerialQueue(label: "jp.qleap.shiori.persistence", qos: .utility)
        let context: ModelContext = queue.sync {
            let context = ModelContext(modelContainer)
            context.autosaveEnabled = false
            return context
        }
        self.queue = queue
        self.modelContainer = modelContainer
        modelExecutor = DefaultSerialModelExecutor(modelContext: context)
    }

    /// Test seam: remaining forced failures per fault point (see `injectFaults`).
    private var pendingFaults: [PersistenceFaultPoint: Int] = [:]

    public static func makeInBackground(container: ModelContainer) async -> ShioriPersistenceActor {
        ShioriPersistenceActor(modelContainer: container)
    }

    /// Returns after everything submitted earlier has run.
    func waitUntilIdle() {}

    // MARK: Reads

    /// Throws on the first failed fetch (never a partial / empty snapshot), so callers can tell "empty store"
    /// apart from "unreadable store" and refuse to overwrite it. Rows this version does not understand are left in the
    /// store and only reported.
    public func loadSnapshot() throws -> PersistedLibrarySnapshot {
        try injectedFault(.fetch)
        var books: [MangaItem] = []
        var skippedBookIds: Set<String> = []
        for row in try modelContext.fetch(FetchDescriptor<CachedBookEntity>()) {
            if let book = row.toMangaItem() {
                books.append(book)
            } else {
                skippedBookIds.insert(row.id)
            }
        }
        if !skippedBookIds.isEmpty {
            Self.logger.error("Skipped \(skippedBookIds.count, privacy: .public) stored books with an unknown source.")
        }
        let bookmarks = try modelContext.fetch(FetchDescriptor<CachedBookmarkEntity>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)],
        )).map { $0.toBookmark() }
        let history = try modelContext.fetch(FetchDescriptor<CachedReadingHistoryEntity>(
            sortBy: [SortDescriptor(\.readAt, order: .reverse)],
        )).map { $0.toEntry() }
        let shelves = try modelContext.fetch(FetchDescriptor<CachedCustomShelfEntity>(
            sortBy: [SortDescriptor(\.sortOrder)],
        )).map { $0.toShelf() }
        let outbox = try PendingMutationPersistence.fetchAllWithDiagnostics(in: modelContext)
        return PersistedLibrarySnapshot(
            books: books,
            bookmarks: bookmarks,
            history: history,
            shelves: shelves,
            pendingMutations: outbox.mutations,
            skippedBookCount: skippedBookIds.count,
            skippedBookIds: skippedBookIds,
            skippedPendingMutationCount: outbox.skippedCount,
        )
    }

    public func fetchCachedJellyfinFolder(serverId: String, parentId: String) -> [JellyfinBaseItem] {
        let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
            predicate: #Predicate { $0.serverId == serverId && $0.parentId == parentId },
            sortBy: [SortDescriptor(\.sortIndex)],
        )
        return ((try? modelContext.fetch(descriptor)) ?? []).map { $0.toJellyfinItem() }
    }

    // MARK: Writes

    /// Diff-only batch upsert: rows whose stored values already equal the item are left untouched
    /// (no dirtying, no `lastSyncedAt` churn). Returns the number of inserted or modified rows.
    @discardableResult
    public func upsertBooksBatch(_ items: [MangaItem]) throws -> Int {
        try transaction { try ShioriBookWriter.upsert(items, in: $0) }
    }

    /// Applies the batch as one transaction: any failed fetch or save rolls the context back (nothing half-applied
    /// leaks into the next save) and rethrows, so the caller can keep the batch for a retry.
    public func apply(_ batch: PersistenceBatch) throws {
        guard !batch.isEmpty else { return }
        try transaction { try Self.stage(batch, in: $0) }
    }

    private func transaction<T>(_ body: (ModelContext) throws -> T) throws -> T {
        let context = modelContext
        do {
            let result = try body(context)
            try injectedFault(.save)
            if context.hasChanges {
                try context.save()
            }
            return result
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Makes the next `count` fetch (`loadSnapshot`) or save (`apply` / `upsertBooksBatch`) calls throw. Tests only.
    func injectFaults(_ point: PersistenceFaultPoint, count: Int = 1) {
        pendingFaults[point] = count
    }

    private func injectedFault(_ point: PersistenceFaultPoint) throws {
        guard let remaining = pendingFaults[point], remaining > 0 else { return }
        pendingFaults[point] = remaining - 1
        throw InjectedPersistenceFault(point: point)
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func stage(_ batch: PersistenceBatch, in context: ModelContext) throws {
        // Books
        for id in batch.bookDeletes {
            let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == id })
            for entity in try context.fetch(descriptor) {
                context.delete(entity)
            }
        }
        try ShioriBookWriter.upsert(Array(batch.bookUpserts.values), in: context)

        try PendingMutationPersistence.stage(batch, in: context)

        // Bookmarks
        for bookId in batch.bookmarkDeletesForBooks {
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.bookId == bookId })
            for entity in try context.fetch(descriptor) {
                context.delete(entity)
            }
        }
        for id in batch.bookmarkDeletes {
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == id })
            for entity in try context.fetch(descriptor) {
                context.delete(entity)
            }
        }
        for mark in batch.bookmarkUpserts.values {
            let targetId = mark.id
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == targetId })
            if let existing = try context.fetch(descriptor).first {
                existing.update(from: mark)
            } else {
                context.insert(CachedBookmarkEntity(from: mark))
            }
        }

        // History
        if let replacement = batch.historyReplacement {
            for entity in try context.fetch(FetchDescriptor<CachedReadingHistoryEntity>()) {
                context.delete(entity)
            }
            for entry in replacement {
                context.insert(CachedReadingHistoryEntity(from: entry))
            }
        }
        for bookId in batch.historyDeletesForBooks {
            let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(predicate: #Predicate { $0.bookId == bookId })
            for entity in try context.fetch(descriptor) {
                context.delete(entity)
            }
        }
        for entry in batch.historyUpserts.values {
            let targetBookId = entry.bookId
            let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(predicate: #Predicate { $0.bookId == targetBookId })
            if let existing = try context.fetch(descriptor).first {
                existing.bookTitle = entry.bookTitle
                existing.pageIndex = entry.pageIndex
                existing.totalPages = entry.totalPages
                existing.readAt = entry.readAt
            } else {
                context.insert(CachedReadingHistoryEntity(from: entry))
            }
        }

        // Shelves
        if let shelves = batch.shelvesReplacement {
            for entity in try context.fetch(FetchDescriptor<CachedCustomShelfEntity>()) {
                context.delete(entity)
            }
            for (idx, shelf) in shelves.enumerated() {
                context.insert(CachedCustomShelfEntity(from: shelf, sortOrder: idx))
            }
        }

        // Jellyfin folder cache
        for save in batch.folderSaves.values {
            let serverId = save.serverId
            let parentId = save.parentId
            let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
                predicate: #Predicate { $0.serverId == serverId && $0.parentId == parentId },
            )
            for existing in try context.fetch(descriptor) {
                context.delete(existing)
            }
            for (idx, item) in save.items.enumerated() {
                context.insert(CachedJellyfinFolderEntity(serverId: serverId, parentId: parentId, item: item, sortIndex: idx))
            }
        }
    }
}

enum PersistenceFaultPoint: Sendable {
    case fetch
    case save
}

struct InjectedPersistenceFault: Error {
    let point: PersistenceFaultPoint
}

/// Shared diff-only book upsert used by both the background actor and the synchronous main-context store.
/// Rows of a newer app version with an unknown source are never overwritten.
enum ShioriBookWriter {
    @discardableResult
    static func upsert(_ items: [MangaItem], in context: ModelContext, now: Date = Date()) throws -> Int {
        guard !items.isEmpty else { return 0 }
        var byId: [String: CachedBookEntity] = [:]
        if items.count > 24 {
            let all = try context.fetch(FetchDescriptor<CachedBookEntity>())
            byId.reserveCapacity(all.count)
            for entity in all {
                byId[entity.id] = entity
            }
        } else {
            for item in items {
                let targetId = item.id
                let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == targetId })
                if let entity = try context.fetch(descriptor).first {
                    byId[targetId] = entity
                }
            }
        }

        var changed = 0
        for item in items {
            if let existing = byId[item.id] {
                guard BookSource(rawValue: existing.sourceRaw) != nil, !existing.matches(item) else { continue }
                existing.update(from: item, syncedAt: now)
                changed += 1
            } else {
                let entity = CachedBookEntity(from: item, syncedAt: now)
                context.insert(entity)
                byId[item.id] = entity
                changed += 1
            }
        }
        return changed
    }
}
