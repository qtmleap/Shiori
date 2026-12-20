import Foundation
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

    public static func makeInBackground(container: ModelContainer) async -> ShioriPersistenceActor {
        ShioriPersistenceActor(modelContainer: container)
    }

    // MARK: Reads

    public func loadSnapshot() -> PersistedLibrarySnapshot {
        let books = ((try? modelContext.fetch(FetchDescriptor<CachedBookEntity>())) ?? []).map { $0.toMangaItem() }
        let bookmarks = ((try? modelContext.fetch(FetchDescriptor<CachedBookmarkEntity>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)],
        ))) ?? []).map { $0.toBookmark() }
        let history = ((try? modelContext.fetch(FetchDescriptor<CachedReadingHistoryEntity>(
            sortBy: [SortDescriptor(\.readAt, order: .reverse)],
        ))) ?? []).map { $0.toEntry() }
        let shelves = ((try? modelContext.fetch(FetchDescriptor<CachedCustomShelfEntity>(
            sortBy: [SortDescriptor(\.sortOrder)],
        ))) ?? []).map { $0.toShelf() }
        return PersistedLibrarySnapshot(books: books, bookmarks: bookmarks, history: history, shelves: shelves)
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
    public func upsertBooksBatch(_ items: [MangaItem]) -> Int {
        let changed = ShioriBookWriter.upsert(items, in: modelContext)
        if modelContext.hasChanges { try? modelContext.save() }
        return changed
    }

    // swiftlint:disable:next cyclomatic_complexity
    public func apply(_ batch: PersistenceBatch) {
        guard !batch.isEmpty else { return }
        let context = modelContext

        // Books
        for id in batch.bookDeletes {
            let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == id })
            for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        }
        ShioriBookWriter.upsert(Array(batch.bookUpserts.values), in: context)

        // Bookmarks
        for bookId in batch.bookmarkDeletesForBooks {
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.bookId == bookId })
            for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        }
        for id in batch.bookmarkDeletes {
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == id })
            for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        }
        for mark in batch.bookmarkUpserts.values {
            let targetId = mark.id
            let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == targetId })
            if let existing = try? context.fetch(descriptor).first {
                existing.update(from: mark)
            } else {
                context.insert(CachedBookmarkEntity(from: mark))
            }
        }

        // History
        if let replacement = batch.historyReplacement {
            for entity in (try? context.fetch(FetchDescriptor<CachedReadingHistoryEntity>())) ?? [] {
                context.delete(entity)
            }
            for entry in replacement.prefix(120) {
                context.insert(CachedReadingHistoryEntity(from: entry))
            }
        }
        for bookId in batch.historyDeletesForBooks {
            let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(predicate: #Predicate { $0.bookId == bookId })
            for entity in (try? context.fetch(descriptor)) ?? [] { context.delete(entity) }
        }
        for entry in batch.historyUpserts.values {
            let targetBookId = entry.bookId
            let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(predicate: #Predicate { $0.bookId == targetBookId })
            if let existing = try? context.fetch(descriptor).first {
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
            for entity in (try? context.fetch(FetchDescriptor<CachedCustomShelfEntity>())) ?? [] {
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
            for existing in (try? context.fetch(descriptor)) ?? [] { context.delete(existing) }
            for (idx, item) in save.items.enumerated() {
                context.insert(CachedJellyfinFolderEntity(serverId: serverId, parentId: parentId, item: item, sortIndex: idx))
            }
        }

        if context.hasChanges {
            try? context.save()
        }
    }
}

/// Shared diff-only book upsert used by both the background actor and the synchronous main-context store.
enum ShioriBookWriter {
    @discardableResult
    static func upsert(_ items: [MangaItem], in context: ModelContext, now: Date = Date()) -> Int {
        guard !items.isEmpty else { return 0 }
        var byId: [String: CachedBookEntity] = [:]
        if items.count > 24 {
            let all = (try? context.fetch(FetchDescriptor<CachedBookEntity>())) ?? []
            byId.reserveCapacity(all.count)
            for entity in all { byId[entity.id] = entity }
        } else {
            for item in items {
                let targetId = item.id
                let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == targetId })
                if let entity = try? context.fetch(descriptor).first {
                    byId[targetId] = entity
                }
            }
        }

        var changed = 0
        for item in items {
            if let existing = byId[item.id] {
                guard !existing.matches(item) else { continue }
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
