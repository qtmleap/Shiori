import Foundation
import SwiftData

// MARK: - Synchronous main-context store (compatibility / tests / tiny reads)

/// SwiftData-backed local cache & persistence engine (synchronous main-context API).
///
/// `LibraryStore` no longer writes through this type — all app writes go through
/// `ShioriPersistenceWriter` → `ShioriPersistenceActor` in the background. This class remains for tests,
/// small synchronous reads (e.g. cached Jellyfin folder listings) and backwards compatibility.
@MainActor
public final class ShioriSwiftDataStore {
    public let container: ModelContainer
    private let context: ModelContext

    public init(inMemory: Bool = false) throws {
        container = try ShioriPersistenceSchema.makeContainer(inMemory: inMemory)
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    /// Opens (or creates) the on-disk store at `url`. Throws, without replacing the file, when it is not a
    /// readable store.
    public convenience init(url: URL) throws {
        try self.init(container: ShioriPersistenceSchema.makeContainer(url: url))
    }

    public init(container: ModelContainer) {
        self.container = container
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    // MARK: - Books

    public func fetchAllBooks() -> [MangaItem] {
        let descriptor = FetchDescriptor<CachedBookEntity>()
        guard let entities = try? context.fetch(descriptor) else { return [] }
        return entities.map { $0.toMangaItem() }
    }

    public func upsertBook(_ item: MangaItem) {
        upsertBooksBatch([item])
    }

    /// Diff-only: unchanged rows are not modified. Returns the number of inserted / modified rows.
    @discardableResult
    public func upsertBooksBatch(_ items: [MangaItem]) -> Int {
        do {
            let changed = try ShioriBookWriter.upsert(items, in: context)
            if context.hasChanges { try context.save() }
            return changed
        } catch {
            context.rollback()
            return 0
        }
    }

    public func deleteBook(id: String) {
        let descriptor = FetchDescriptor<CachedBookEntity>(predicate: #Predicate { $0.id == id })
        if let existing = try? context.fetch(descriptor).first {
            context.delete(existing)
            try? context.save()
        }
    }

    // MARK: - Bookmarks

    public func fetchAllBookmarks() -> [ShioriBookmark] {
        let descriptor = FetchDescriptor<CachedBookmarkEntity>(sortBy: [SortDescriptor(\.updatedAt, order: .reverse)])
        return ((try? context.fetch(descriptor)) ?? []).map { $0.toBookmark() }
    }

    public func upsertBookmark(_ mark: ShioriBookmark) {
        let targetId = mark.id
        let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == targetId })
        if let existing = try? context.fetch(descriptor).first {
            existing.update(from: mark)
        } else {
            context.insert(CachedBookmarkEntity(from: mark))
        }
        try? context.save()
    }

    public func deleteBookmark(id: String) {
        let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.id == id })
        if let existing = try? context.fetch(descriptor).first {
            context.delete(existing)
            try? context.save()
        }
    }

    public func deleteBookmarks(forBookId bookId: String) {
        let descriptor = FetchDescriptor<CachedBookmarkEntity>(predicate: #Predicate { $0.bookId == bookId })
        for entity in (try? context.fetch(descriptor)) ?? [] {
            context.delete(entity)
        }
        try? context.save()
    }

    // MARK: - Reading History

    public func fetchAllHistory() -> [ReadingHistoryEntry] {
        let descriptor = FetchDescriptor<CachedReadingHistoryEntity>(sortBy: [SortDescriptor(\.readAt, order: .reverse)])
        return ((try? context.fetch(descriptor)) ?? []).map { $0.toEntry() }
    }

    public func replaceHistory(_ entries: [ReadingHistoryEntry]) {
        let existing = (try? context.fetch(FetchDescriptor<CachedReadingHistoryEntity>())) ?? []
        for entity in existing { context.delete(entity) }
        for entry in entries.prefix(120) {
            context.insert(CachedReadingHistoryEntity(from: entry))
        }
        try? context.save()
    }

    public func appendHistory(_ entry: ReadingHistoryEntry) {
        context.insert(CachedReadingHistoryEntity(from: entry))
        try? context.save()
    }

    /// Lightweight single-book history upsert so page turns never delete and re-insert all 100 rows.
    public func upsertHistoryEntry(_ entry: ReadingHistoryEntry) {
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
        try? context.save()
    }

    // MARK: - Custom Shelves

    public func fetchAllShelves() -> [CustomShelf] {
        let descriptor = FetchDescriptor<CachedCustomShelfEntity>(sortBy: [SortDescriptor(\.sortOrder)])
        return ((try? context.fetch(descriptor)) ?? []).map { $0.toShelf() }
    }

    public func replaceShelves(_ shelves: [CustomShelf]) {
        let existing = (try? context.fetch(FetchDescriptor<CachedCustomShelfEntity>())) ?? []
        for entity in existing { context.delete(entity) }
        for (idx, shelf) in shelves.enumerated() {
            context.insert(CachedCustomShelfEntity(from: shelf, sortOrder: idx))
        }
        try? context.save()
    }

    // MARK: - Remote Outbox

    public func fetchAllPendingRemoteMutations() -> [PendingRemoteMutation] {
        (try? PendingMutationPersistence.fetchAll(in: context)) ?? []
    }

    // MARK: - Cached Remote Jellyfin Folder Listings

    public func fetchCachedJellyfinFolder(serverId: String, parentId: String) -> [JellyfinBaseItem] {
        let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
            predicate: #Predicate { $0.serverId == serverId && $0.parentId == parentId },
            sortBy: [SortDescriptor(\.sortIndex)],
        )
        return ((try? context.fetch(descriptor)) ?? []).map { $0.toJellyfinItem() }
    }

    public func saveJellyfinFolder(serverId: String, parentId: String, items: [JellyfinBaseItem]) {
        let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
            predicate: #Predicate { $0.serverId == serverId && $0.parentId == parentId },
        )
        for existing in (try? context.fetch(descriptor)) ?? [] {
            context.delete(existing)
        }
        for (idx, item) in items.enumerated() {
            context.insert(CachedJellyfinFolderEntity(serverId: serverId, parentId: parentId, item: item, sortIndex: idx))
        }
        try? context.save()
    }

    /// Deletes all listings stored under `serverId`; throws when they are still there.
    func deleteCachedJellyfinFolders(serverId: String) throws {
        do {
            try context.delete(model: CachedJellyfinFolderEntity.self, where: #Predicate { $0.serverId == serverId })
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    public func clearCachedJellyfinFolders(serverId: String? = nil) {
        let entities: [CachedJellyfinFolderEntity]
        if let serverId {
            let descriptor = FetchDescriptor<CachedJellyfinFolderEntity>(
                predicate: #Predicate { $0.serverId == serverId },
            )
            entities = (try? context.fetch(descriptor)) ?? []
        } else {
            entities = (try? context.fetch(FetchDescriptor<CachedJellyfinFolderEntity>())) ?? []
        }
        for entity in entities { context.delete(entity) }
        try? context.save()
    }
}
